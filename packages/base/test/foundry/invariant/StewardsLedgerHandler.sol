// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test } from "forge-std/Test.sol";
import { console2 } from "forge-std/console2.sol";

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { IStewardsLedger } from "../../../contracts/rain/interfaces/IStewardsLedger.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";
import { MockStewardsLedger } from "../../../contracts/test/MockStewardsLedger.sol";


/**
 * @notice Drives one merchant's ledger directly, without a fork or token transfers.
 * @dev The fixture must configure a fresh merchant. Swipe amounts, repayments, and verified weekly revenue
 *      are all in cents: 1000000 represents one dollar.
 */
contract StewardsLedgerHandler is Test {
    using PackedSwipes for uint256;
    using Math for uint256;

    uint256 public constant ONE_DOLLAR = 100;
    uint256 public constant MAX_SWIPE_AMOUNT = 100_000 * ONE_DOLLAR;
    uint256 public constant MIN_WEEKLY_REVENUE = 100 * ONE_DOLLAR;
    uint256 public constant MAX_WEEKLY_REVENUE = 1_000_000 * ONE_DOLLAR;

    MockStewardsLedger public immutable ledger;
    uint256 public immutable merchantId;
    uint256 public immutable ONE_FACTOR_BPS;

    uint256 public allOpenedPrincipal;
    uint256 public allOpenedFactor;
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
        vm.assume(maxAmount >= ONE_DOLLAR);
        uint48 amount = uint48(bound(_amountSeed, ONE_DOLLAR, maxAmount));

        ledger.openMCA(merchantId, amount);
        _appendSwipe(merchant, amount);
        allOpenedPrincipal += uint256(amount);
        allOpenedFactor += (uint256(amount) * merchant.factorForNewSwipes / ONE_FACTOR_BPS) - uint256(amount);
    }

    function repayRandomAmount(uint256 _amountSeed) external {
        vm.assume(_swipes.length > 0);
        uint256 amount = bound(_amountSeed, 1, calculateOutstanding());
        _repay(amount);
    }

    function repayExpectedAmount() external {
        vm.assume(_swipes.length > 0);

        uint256 outstanding = calculateOutstanding();
        uint256 expectedAmount = ledger.getExpectedRepaymentAmount(merchantId);

        if (outstanding < expectedAmount) {
            _repay(outstanding);
        } else {
            _repay(expectedAmount);
        }

    }

    function updateVerifiedWeeklyRevenue(uint256 _revenueSeed) external {
        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        merchant.verifiedWeeklyRevenue = bound(_revenueSeed, MIN_WEEKLY_REVENUE, MAX_WEEKLY_REVENUE);
        _configureMerchant(merchant);
    }

    function updateFactorForNewSwipes(uint256 _factorSeed) external {
        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        merchant.factorForNewSwipes = uint48(bound(_factorSeed, ONE_FACTOR_BPS + 1, 2 * ONE_FACTOR_BPS));
        _configureMerchant(merchant);
    }

    function setMaxSpecifiedPercentage(uint256 _percentageSeed) external {
        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        merchant.maxSpecifiedPercentage = bound(_percentageSeed, 0, ONE_FACTOR_BPS - 1);
        _configureMerchant(merchant);
    }

    function getSwipes() external view returns (uint256[] memory) {
        return _swipes;
    }

    function swipesLength() external view returns (uint256) {
        return _swipes.length;
    }

    function calculateOutstanding() public view returns (uint256 outstanding) {
        uint256 verifiedWeeklyRevenue = ledger.getMerchant(merchantId).verifiedWeeklyRevenue;
        for (uint256 i; i < _swipes.length; ++i) {
            uint256 packed = _swipes[i];
            uint256 principalOutstanding = packed.getPrincipalOutstanding();
            uint256 factorRate = packed.getFactorRate();

            uint256 payoffAmount = principalOutstanding * factorRate / ONE_FACTOR_BPS;
            uint256 repaymentAmount = verifiedWeeklyRevenue * packed.getSwipePercentage() / ONE_FACTOR_BPS;
            if (repaymentAmount > payoffAmount) repaymentAmount = payoffAmount;

            uint256 principalRepaid = repaymentAmount.mulDiv(ONE_FACTOR_BPS, factorRate, Math.Rounding.Up);
            outstanding += repaymentAmount;

            if (principalRepaid != principalOutstanding) {
                outstanding += ((principalOutstanding - principalRepaid) * factorRate / ONE_FACTOR_BPS);
            }
        }

        return outstanding;
    }

    function _appendSwipe(IStewardsLedger.Merchant memory _merchant, uint48 _amount) internal {
        uint256 swipePercentage = uint256(_amount) * _merchant.factorForNewSwipes / (_merchant.verifiedWeeklyRevenue * 52);
        _swipes.push(PackedSwipes.packSwipe(
            _merchant.swipesCounter,
            _amount,
            _amount,
            _merchant.factorForNewSwipes,
            uint48(swipePercentage)
        ));
    }

    function _repay(uint256 _amount) internal {
        IStewardsLedger.Merchant memory merchantBefore = ledger.getMerchant(merchantId);
        IStewardsLedger.MerchantRepaymentInfo memory info = IStewardsLedger.MerchantRepaymentInfo({
            merchantId: merchantId,
            swipes: _swipes,
            repayAmount: _amount,
            isClosureWithWriteoff: false
        });
        uint256[] memory updatedSwipes = ledger.repay(info);

        IStewardsLedger.Merchant memory merchantAfter = ledger.getMerchant(merchantId);
        uint256 principalRepaid = uint256(merchantBefore.outstandingPrincipal) - merchantAfter.outstandingPrincipal;
        uint256 factorRepaidBefore = merchantBefore.totalRepaidAmount - merchantBefore.totalPrincipalRepaid;
        uint256 factorRepaidAfter = merchantAfter.totalRepaidAmount - merchantAfter.totalPrincipalRepaid;

        assertEq(
            merchantAfter.totalRepaidAmount - merchantBefore.totalRepaidAmount,
            _amount,
            "Total repaid must increase by the repayment amount"
        );
        assertEq(
            merchantAfter.totalPrincipalRepaid - merchantBefore.totalPrincipalRepaid,
            principalRepaid,
            "Principal repaid must equal the decrease in outstanding principal"
        );
        assertEq(
            principalRepaid + (factorRepaidAfter - factorRepaidBefore),
            _amount,
            "Principal and factor repaid must equal the repayment amount"
        );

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
