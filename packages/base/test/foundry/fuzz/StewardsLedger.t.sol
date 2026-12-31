// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test, Vm } from "forge-std/Test.sol";
import { console2 } from "forge-std/console2.sol";

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { IStewardsLedger } from "../../../contracts/rain/interfaces/IStewardsLedger.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";
import { MockStewardsLedger } from "../../../contracts/test/MockStewardsLedger.sol";


contract StewardsLedgerTest is Test {
    using PackedSwipes for uint256;
    using Math for uint256;

    uint256 internal constant MERCHANT_ID = 0;

    // Ledger expects 2 decimals for money values and 12 decimals for percentages
    uint256 internal constant VERIFIED_WEEKLY_REVENUE = 500_000; // $5,000
    uint256 internal constant MAX_SPECIFIED_PERCENTAGE = 50_000_000_000; // 5%
    uint48 internal constant FACTOR_FOR_NEW_SWIPES = 1_400_000_000_000; // 1.4x

    MockStewardsLedger internal ledger;

    function setUp() public {
        ledger = new MockStewardsLedger();
        ledger.configureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            MAX_SPECIFIED_PERCENTAGE,
            FACTOR_FOR_NEW_SWIPES,
            true
        );
    }

    // =========================================================
    // ===============       configureMerchant               =============
    // =========================================================

    function test_configureMerchant_worksNormally() public {
        uint256 merchantId = MERCHANT_ID + 1;
        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MerchantConfigured(merchantId, 750_000, 100_000_000_000, 1_200_000_000_000, true);
        ledger.configureMerchant(merchantId, 750_000, 100_000_000_000, 1_200_000_000_000, true);

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(merchantId);
        assertEq(merchant.verifiedWeeklyRevenue, 750_000, "verifiedWeeklyRevenue");
        assertEq(merchant.maxSpecifiedPercentage, 100_000_000_000, "maxSpecifiedPercentage");
        assertEq(merchant.factorForNewSwipes, 1_200_000_000_000, "factorForNewSwipes");
        assertTrue(merchant.enabled, "enabled");
        assertEq(merchant.outstandingPrincipal, 0, "outstandingPrincipal");
        assertEq(merchant.existingHolds, 0, "existingHolds");
        assertEq(merchant.currentTotalSwipePercentage, 0, "currentTotalSwipePercentage");
        assertEq(merchant.swipesCounter, 0, "swipesCounter");
        assertEq(merchant.openSwipesHash, bytes32(0), "openSwipesHash");
        assertEq(merchant.totalRepaidAmount, 0, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 0, "totalPrincipalRepaid");
    }

    function test_configureMerchant_failsIfFactorRateLessThan1BPS() public {
        uint48 factorRate = ledger.ONE_FACTOR_BPS() - 1;
        vm.expectRevert(bytes("StewardsLedger: Invalid factor"));
        ledger.configureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            MAX_SPECIFIED_PERCENTAGE,
            factorRate,
            true
        );

        vm.expectRevert(bytes("StewardsLedger: Invalid factor"));
        ledger.configureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            MAX_SPECIFIED_PERCENTAGE,
            factorRate + 1,
            true
        );
    }

    function test_configureMerchant_failsIfMaxPercentageGreaterThan1BPS() public {
        uint256 maxPercentage = ledger.ONE_FACTOR_BPS() + 1;
        vm.expectRevert(bytes("StewardsLedger: Invalid max percentage"));
        ledger.configureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            maxPercentage,
            FACTOR_FOR_NEW_SWIPES,
            true
        );

        vm.expectRevert(bytes("StewardsLedger: Invalid max percentage"));
        ledger.configureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            maxPercentage - 1,
            FACTOR_FOR_NEW_SWIPES,
            true
        );
    }

    // =========================================================
    // ===============       holds               =============
    // =========================================================

    function test_placeHold(uint64 _amount) public {
        ledger.placeHold(MERCHANT_ID, _amount);
        assertEq(ledger.getMerchant(MERCHANT_ID).existingHolds, _amount);

        ledger.placeHold(MERCHANT_ID, type(uint64).max - _amount);
        assertEq(ledger.getMerchant(MERCHANT_ID).existingHolds, type(uint64).max);
    }

    function test_releaseHold(uint64 _hold, uint64 _release) public {
        _release = uint64(bound(_release, 0, _hold));
        ledger.placeHold(MERCHANT_ID, _hold);

        ledger.releaseHold(MERCHANT_ID, _release);
        assertEq(ledger.getMerchant(MERCHANT_ID).existingHolds, _hold - _release);
    }

    // =========================================================
    // ===============       openMCA               =============
    // =========================================================

    function test_openMCA_worksNormally(uint64 amount) public {
        amount = uint64(bound(amount, 1, ledger.calculateCreditLimit(MERCHANT_ID)));
        uint48 expectedSwipePercentage = uint48(
            uint256(amount) * FACTOR_FOR_NEW_SWIPES / (VERIFIED_WEEKLY_REVENUE * 52)
        );

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MCAOpened(MERCHANT_ID, 0, amount, FACTOR_FOR_NEW_SWIPES, expectedSwipePercentage);
        ledger.openMCA(MERCHANT_ID, amount);

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, amount, "outstandingPrincipal");
        assertEq(merchant.existingHolds, 0, "existingHolds");
        assertEq(merchant.swipesCounter, 1, "swipesCounter");
        assertEq(merchant.currentTotalSwipePercentage, expectedSwipePercentage, "currentTotalSwipePercentage");
        assertEq(merchant.totalRepaidAmount, 0, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 0, "totalPrincipalRepaid");

        uint256 swipe = PackedSwipes.packSwipe(0, amount, amount, FACTOR_FOR_NEW_SWIPES, expectedSwipePercentage);
        assertEq(merchant.openSwipesHash, keccak256(abi.encode(bytes32(0), swipe)), "openSwipesHash");
    }

    function test_openMCA_worksNormallyForSecondSwipe(uint32 amount1, uint32 amount2) public {
        // @todo
    }

    function test_openMCA_worksNormallyOneDollar() public {
        uint64 oneDollar = 100;
        uint48 expectedSwipePercentage = 5_384_615; // 100 * 1_400_000_000_000 / (500_000 * 52).
        ledger.openMCA(MERCHANT_ID, oneDollar);

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, oneDollar);
        assertEq(merchant.existingHolds, 0);
        assertEq(merchant.swipesCounter, 1);
        assertEq(merchant.currentTotalSwipePercentage, expectedSwipePercentage);

        uint256 swipe = PackedSwipes.packSwipe(0, oneDollar, oneDollar, FACTOR_FOR_NEW_SWIPES, expectedSwipePercentage);
        assertEq(merchant.openSwipesHash, keccak256(abi.encode(bytes32(0), swipe)));
    }

    function test_openMCA_failsIfAmountIsZero() public {
        vm.expectRevert(bytes("StewardsLedger: Invalid MCA amount"));
        ledger.openMCA(MERCHANT_ID, 0);
    }

    // =========================================================
    // ======       _executeMerchantRepayment               =====
    // =========================================================

    function test_executeMerchantRepayment_worksNormally_oneSwipeNormalRepayment() public {
        // A $520 advance at 1.4x repays $14 per week: $10 principal and $4 factor.
        uint64 amount = 52_000;
        uint48 swipePercentage = 2_800_000_000;
        ledger.openMCA(MERCHANT_ID, amount);
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 1_400, "expectedRepaymentAmount");

        uint256[] memory swipes = new uint256[](1);
        swipes[0] = PackedSwipes.packSwipe(0, amount, amount, FACTOR_FOR_NEW_SWIPES, swipePercentage);

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MerchantRepaid(MERCHANT_ID, 1_400, 1_000, 400, 51_000);
        uint256[] memory updatedSwipes = ledger.repay(IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: swipes,
            repayAmount: 1_400,
            isClosureWithWriteoff: false
        }));

        uint256 expectedSwipe = PackedSwipes.packSwipe(0, amount, 51_000, FACTOR_FOR_NEW_SWIPES, swipePercentage);
        assertEq(updatedSwipes.length, 1, "swipes.length");
        assertEq(updatedSwipes[0], expectedSwipe, "updatedSwipe");

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, 51_000, "outstandingPrincipal");
        assertEq(merchant.totalRepaidAmount, 1_400, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 1_000, "totalPrincipalRepaid");
        assertEq(merchant.currentTotalSwipePercentage, swipePercentage, "currentTotalSwipePercentage");
        assertEq(merchant.openSwipesHash, keccak256(abi.encode(bytes32(0), expectedSwipe)), "openSwipesHash");
        assertEq(merchant.swipesCounter, 1, "swipesCounter");
        assertEq(merchant.existingHolds, 0, "existingHolds");
    }

    function test_executeMerchantRepayment_worksNormally_oneSwipeFullRepayment() public {
        // Fully repaying a $520 advance at 1.4x costs $728, including $208 factor.
        uint64 amount = 52_000;
        uint48 swipePercentage = 2_800_000_000;
        ledger.openMCA(MERCHANT_ID, amount);

        uint256[] memory swipes = new uint256[](1);
        swipes[0] = PackedSwipes.packSwipe(0, amount, amount, FACTOR_FOR_NEW_SWIPES, swipePercentage);

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MCAClosed(MERCHANT_ID, 0);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MerchantRepaid(MERCHANT_ID, 72_800, 52_000, 20_800, 0);
        uint256[] memory updatedSwipes = ledger.repay(IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: swipes,
            repayAmount: 72_800,
            isClosureWithWriteoff: false
        }));

        assertEq(updatedSwipes.length, 1, "swipes.length");
        assertEq(
            updatedSwipes[0],
            PackedSwipes.packSwipe(0, amount, 0, FACTOR_FOR_NEW_SWIPES, swipePercentage),
            "updatedSwipe"
        );

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, 0, "outstandingPrincipal");
        assertEq(merchant.totalRepaidAmount, 72_800, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 52_000, "totalPrincipalRepaid");
        assertEq(merchant.currentTotalSwipePercentage, 0, "currentTotalSwipePercentage");
        assertEq(merchant.openSwipesHash, bytes32(0), "openSwipesHash");
        assertEq(merchant.swipesCounter, 1, "swipesCounter");
        assertEq(merchant.existingHolds, 0, "existingHolds");
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 0, "expectedRepaymentAmount");
    }

    function test_executeMerchantRepayment_worksNormally_twoSwipesNormalRepayment() public {
        // @todo
    }

    function test_executeMerchantRepayment_worksNormally_twoSwipesFullRepayment() public {
        // @todo
    }

    function test_executeMerchantRepayment_worksNormallyWithOneSwipeAndWriteoff() public {
        // @todo
    }

    function test_executeMerchantRepayment_failsWithInvalidSwipesArray() public {
        // @todo
    }

    function test_executeMerchantRepayment_failsWithRepayAmountNotEqualPrincipalPlusFactor() public {
        // @todo
    }

    // =========================================================
    // ===============       helpers               =============
    // =========================================================

    function _calculateOutstanding(uint256[] memory _swipes) internal view returns (uint256 outstanding) {
        uint256 verifiedWeeklyRevenue = ledger.getMerchant(MERCHANT_ID).verifiedWeeklyRevenue;
        uint256 oneFactorBps = ledger.ONE_FACTOR_BPS();
        for (uint256 i; i < _swipes.length; ++i) {
            uint256 packed = _swipes[i];
            uint256 principalOutstanding = packed.getPrincipalOutstanding();
            uint256 factorRate = packed.getFactorRate();

            uint256 payoffAmount = principalOutstanding * factorRate / oneFactorBps;
            uint256 repaymentAmount = verifiedWeeklyRevenue * packed.getSwipePercentage() / oneFactorBps;
            if (repaymentAmount > payoffAmount) repaymentAmount = payoffAmount;

            uint256 principalRepaid = repaymentAmount.mulDiv(oneFactorBps, factorRate, Math.Rounding.Up);
            outstanding += repaymentAmount;

            if (principalRepaid != principalOutstanding) {
                outstanding += ((principalOutstanding - principalRepaid) * factorRate / oneFactorBps);
            }
        }

        return outstanding;
    }
}
