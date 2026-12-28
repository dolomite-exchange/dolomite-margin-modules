// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test } from "forge-std/Test.sol";

import { IStewardsLedger } from "../../../contracts/rain/interfaces/IStewardsLedger.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";
import { MockStewardsLedger } from "../../../contracts/test/MockStewardsLedger.sol";


/**
 * @notice Drives one merchant's ledger directly, without a fork or token transfers.
 * @dev The fixture must configure a fresh merchant. Swipe amounts, repayments, and verified weekly revenue
 *      are all in cents: 100 represents one dollar.
 */
contract StewardsLedgerHandler is Test {
    using PackedSwipes for uint256;

    uint256 public constant ONE_CENT_DECIMALS_ADJUSTMENT = 100;
    uint256 public constant ONE_CENT = 1;
    uint256 public constant MAX_SWIPE_AMOUNT = 10_000 * ONE_CENT_DECIMALS_ADJUSTMENT;
    uint256 public constant MIN_WEEKLY_REVENUE = 100 * ONE_CENT_DECIMALS_ADJUSTMENT;
    uint256 public constant MAX_WEEKLY_REVENUE = 100_000 * ONE_CENT_DECIMALS_ADJUSTMENT;

    MockStewardsLedger public immutable ledger;
    uint256 public immutable merchantId;
    uint256 public immutable ONE_FACTOR_BPS;

    uint256[] private _swipes;

    constructor(MockStewardsLedger _ledger, uint256 _merchantId) {
        ledger = _ledger;
        merchantId = _merchantId;
        ONE_FACTOR_BPS = _ledger.ONE_FACTOR_BPS();
    }

    function createSwipe(uint256 _amountSeed) external {
        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        vm.assume(merchant.enabled);

        uint256 creditLimit = ledger.calculateCreditLimit(merchantId);
        uint256 usedCredit = uint256(merchant.outstandingPrincipal) + merchant.existingHolds;
        vm.assume(creditLimit > usedCredit);

        uint256 maxAmount = creditLimit - usedCredit;
        if (maxAmount > MAX_SWIPE_AMOUNT) maxAmount = MAX_SWIPE_AMOUNT;
        uint48 amount = uint48(bound(_amountSeed, ONE_CENT, maxAmount));

        ledger.openMCA(merchantId, amount);
        _appendSwipe(merchant, amount);
    }

    function repayRandomAmount(uint256 _amountSeed) external {
        vm.assume(_swipes.length > 0);

        uint256 outstanding;
        for (uint256 i; i < _swipes.length; ++i) {
            uint256 packed = _swipes[i];
            outstanding += uint256(packed.getPrincipalOutstanding()) * packed.getFactorRate() / ONE_FACTOR_BPS;
        }

        uint256 amount = bound(_amountSeed, ONE_CENT, outstanding);
        _repay(amount);
    }

    function repayExpectedAmount() external {
        vm.assume(_swipes.length > 0);

        _repay(ledger.getExpectedRepaymentAmount(merchantId));
    }

    function updateVerifiedWeeklyRevenue(uint256 _revenueSeed) external {
        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        merchant.verifiedWeeklyRevenue = bound(_revenueSeed, MIN_WEEKLY_REVENUE, MAX_WEEKLY_REVENUE);
        _configureMerchant(merchant);
    }

    function updateFactorForNewSwipes(uint256 _factorSeed) external {
        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        merchant.factorForNewSwipes = uint32(bound(_factorSeed, ONE_FACTOR_BPS, 2 * ONE_FACTOR_BPS));
        _configureMerchant(merchant);
    }

    function setMaxSpecifiedPercentage(uint256 _percentageSeed) external {
        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        merchant.maxSpecifiedPercentage = bound(_percentageSeed, 0, ONE_FACTOR_BPS);
        _configureMerchant(merchant);
    }

    function getSwipes() external view returns (uint256[] memory) {
        return _swipes;
    }

    function swipesLength() external view returns (uint256) {
        return _swipes.length;
    }

    function _appendSwipe(IStewardsLedger.Merchant memory _merchant, uint48 _amount) internal {
        uint256 swipePercentage = uint256(_amount) * _merchant.factorForNewSwipes / _merchant.verifiedWeeklyRevenue / 52;
        _swipes.push(PackedSwipes.packSwipe(
            _merchant.swipesCounter,
            _amount,
            _amount,
            _merchant.factorForNewSwipes,
            uint32(swipePercentage)
        ));
    }

    function _repay(uint256 _amount) internal {
        IStewardsLedger.MerchantRepaymentInfo memory info = IStewardsLedger.MerchantRepaymentInfo({
            merchantId: merchantId,
            swipes: _swipes,
            repayAmount: _amount,
            isClosureWithWriteoff: false
        });
        uint256[] memory updatedSwipes = ledger.repay(info);

        // Preserve the order of open swipes when removing fully repaid entries.
        uint256 writeIndex;
        for (uint256 i; i < updatedSwipes.length; ++i) {
            uint256 packed = updatedSwipes[i];
            if (packed.getPrincipalOutstanding() != 0) {
                _swipes[writeIndex++] = packed;
            }
        }
        while (_swipes.length > writeIndex) {
            _swipes.pop();
        }
    }

    function _configureMerchant(IStewardsLedger.Merchant memory _merchant) internal {
        ledger.configureMerchant(
            merchantId,
            _merchant.verifiedWeeklyRevenue,
            _merchant.maxSpecifiedPercentage,
            _merchant.factorForNewSwipes,
            _merchant.enabled
        );
    }
}
