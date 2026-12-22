// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test } from "forge-std/Test.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { IStewardsRainAuthRouter } from "../../../contracts/rain/IStewardsRainAuthRouter.sol";
import { StewardsRainAuthRouter } from "../../../contracts/rain/StewardsRainAuthRouter.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";


/**
 * @notice Drives one merchant's ledger using combined authorization/settlement and single-merchant repayments.
 * @dev The fixture must configure a fresh merchant, authorize this handler as a relayer, fund the Stewards vault,
 *      and fund the repayment payer with USDC and approve the router to spend it. Ledger amounts use two decimal
 *      places: 100 represents one dollar. Swipe amounts, repayments, and verified weekly revenue are all in cents.
 */
contract StewardsRainAuthRouterHandler is Test {
    using PackedSwipes for uint256;

    uint256 public constant ONE_CENT_DECIMALS_ADJUSTMENT = 100;
    uint256 public constant ONE_CENT = 1;
    uint256 public constant MAX_SWIPE_AMOUNT = 10_000 * ONE_CENT_DECIMALS_ADJUSTMENT;
    uint256 public constant MIN_WEEKLY_REVENUE = 100 * ONE_CENT_DECIMALS_ADJUSTMENT;
    uint256 public constant MAX_WEEKLY_REVENUE = 100_000 * ONE_CENT_DECIMALS_ADJUSTMENT;

    StewardsRainAuthRouter public immutable router;
    IERC20 public immutable usdc;
    uint256 public immutable merchantId;
    address public immutable repaymentPayer;
    address public immutable dolomiteOwner;
    uint256 public immutable ONE_FACTOR_BPS;

    uint256 public authCounter;
    uint256[] private _swipes;

    constructor(
        StewardsRainAuthRouter _router,
        uint256 _merchantId,
        address _repaymentPayer,
        address _dolomiteOwner
    ) {
        router = _router;
        merchantId = _merchantId;
        repaymentPayer = _repaymentPayer;
        dolomiteOwner = _dolomiteOwner;
        ONE_FACTOR_BPS = _router.ONE_FACTOR_BPS();
        usdc = IERC20(_router.DOLOMITE_MARGIN().getMarketTokenAddress(_router.USDC_MARKET_ID()));
    }

    function createAndSettleSwipe(uint256 _amountSeed) external {
        IStewardsRainAuthRouter.Merchant memory merchant = router.getMerchant(merchantId);
        if (!merchant.enabled) return;

        uint256 creditLimit = router.calculateCreditLimit(merchantId);
        uint256 usedCredit = uint256(merchant.outstandingPrincipal) + merchant.existingHolds;
        if (usedCredit >= creditLimit) return;

        uint256 maxAmount = creditLimit - usedCredit;
        if (maxAmount > MAX_SWIPE_AMOUNT) maxAmount = MAX_SWIPE_AMOUNT;
        uint48 amount = uint48(bound(_amountSeed, ONE_CENT, maxAmount));

        bytes32 authId = keccak256(abi.encode(address(this), merchantId, authCounter++));
        bytes32 authHash = keccak256(abi.encode(authId, amount));
        (IStewardsRainAuthRouter.AuthStatus status,) = router.fundAuth(authId, merchantId, amount, authHash);
        if (status != IStewardsRainAuthRouter.AuthStatus.APPROVED) return;

        router.settleTransaction(authId, merchantId, amount, authHash);
        _appendSwipe(merchant, amount);
    }

    function repayRandomAmount(uint256 _amountSeed) external {
        if (_swipes.length == 0) return;

        uint256 outstanding;
        for (uint256 i; i < _swipes.length; ++i) {
            outstanding += uint256(_swipes[i].getPrincipalOutstanding()) + _swipes[i].getFactorOutstanding();
        }

        uint256 amount = bound(_amountSeed, ONE_CENT, outstanding);
        _repay(amount);
    }

    function repayExpectedAmount() external {
        if (_swipes.length == 0) return;

        _repay(router.getExpectedRepaymentAmount(merchantId));
    }

    function updateVerifiedWeeklyRevenue(uint256 _revenueSeed) external {
        IStewardsRainAuthRouter.Merchant memory merchant = router.getMerchant(merchantId);
        merchant.verifiedWeeklyRevenue = bound(_revenueSeed, MIN_WEEKLY_REVENUE, MAX_WEEKLY_REVENUE);
        _configureMerchant(merchant);
    }

    function updateFactorForNewSwipes(uint256 _factorSeed) external {
        IStewardsRainAuthRouter.Merchant memory merchant = router.getMerchant(merchantId);
        merchant.factorForNewSwipes = uint32(bound(_factorSeed, ONE_FACTOR_BPS, 2 * ONE_FACTOR_BPS));
        _configureMerchant(merchant);
    }

    function setMaxSpecifiedPercentage(uint256 _percentageSeed) external {
        IStewardsRainAuthRouter.Merchant memory merchant = router.getMerchant(merchantId);
        merchant.maxSpecifiedPercentage = bound(_percentageSeed, 0, ONE_FACTOR_BPS);
        _configureMerchant(merchant);
    }

    function getSwipes() external view returns (uint256[] memory) {
        return _swipes;
    }

    function swipesLength() external view returns (uint256) {
        return _swipes.length;
    }

    function _appendSwipe(IStewardsRainAuthRouter.Merchant memory _merchant, uint48 _amount) internal {
        uint256 factorAmount = uint256(_amount) * (_merchant.factorForNewSwipes - ONE_FACTOR_BPS) / ONE_FACTOR_BPS;
        uint256 swipePercentage = uint256(_amount) * _merchant.factorForNewSwipes / _merchant.verifiedWeeklyRevenue / 52;
        _swipes.push(PackedSwipes.packSwipe(
            _merchant.swipesCounter,
            _amount,
            _amount,
            uint48(factorAmount),
            _merchant.factorForNewSwipes,
            uint32(swipePercentage)
        ));
    }

    function _repay(uint256 _amount) internal {
        IStewardsRainAuthRouter.MerchantRepaymentInfo memory info = IStewardsRainAuthRouter.MerchantRepaymentInfo({
            merchantId: merchantId,
            swipes: _swipes,
            repayAmount: _amount,
            isClosureWithWriteoff: false
        });
        // Single-merchant repay uses transferFrom; the signature fields are unused.
        IStewardsRainAuthRouter.RepaymentAuthParams memory authParams;
        authParams.from = repaymentPayer;
        uint256[] memory updatedSwipes = router.repay(info, authParams);

        // The router returns updated balances, including entries omitted from its finalized open-swipes hash.
        delete _swipes;
        for (uint256 i; i < updatedSwipes.length; ++i) {
            uint256 packed = updatedSwipes[i];
            if (packed.getPrincipalOutstanding() != 0 || packed.getFactorOutstanding() != 0) {
                _swipes.push(packed);
            }
        }
    }

    function _configureMerchant(IStewardsRainAuthRouter.Merchant memory _merchant) internal {
        vm.prank(dolomiteOwner);
        router.ownerConfigureMerchant(
            merchantId,
            _merchant.verifiedWeeklyRevenue,
            _merchant.maxSpecifiedPercentage,
            _merchant.factorForNewSwipes,
            _merchant.enabled
        );
    }
}
