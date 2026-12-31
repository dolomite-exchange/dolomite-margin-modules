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

    function test_placeHold(bytes32 _authId, uint64 _amount) public {
        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.HoldPlaced(MERCHANT_ID, _authId, _amount);
        ledger.placeHold(MERCHANT_ID, _authId, _amount);
        assertEq(ledger.getMerchant(MERCHANT_ID).existingHolds, _amount);

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.HoldPlaced(MERCHANT_ID, _authId, type(uint64).max - _amount);
        ledger.placeHold(MERCHANT_ID, _authId, type(uint64).max - _amount);
        assertEq(ledger.getMerchant(MERCHANT_ID).existingHolds, type(uint64).max);
    }

    function test_releaseHold(bytes32 _authId, uint64 _hold, uint64 _release) public {
        _release = uint64(bound(_release, 0, _hold));
        ledger.placeHold(MERCHANT_ID, _authId, _hold);

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.HoldReleased(MERCHANT_ID, _authId, _release);
        ledger.releaseHold(MERCHANT_ID, _authId, _release);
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
        uint256 creditLimit = ledger.calculateCreditLimit(MERCHANT_ID);
        amount1 = uint32(bound(amount1, 1, creditLimit - 1));
        amount2 = uint32(bound(amount2, 1, creditLimit - amount1));
        uint48 swipePercentage1 = uint48(
            uint256(amount1) * FACTOR_FOR_NEW_SWIPES / (VERIFIED_WEEKLY_REVENUE * 52)
        );
        uint48 swipePercentage2 = uint48(
            uint256(amount2) * FACTOR_FOR_NEW_SWIPES / (VERIFIED_WEEKLY_REVENUE * 52)
        );
        ledger.openMCA(MERCHANT_ID, amount1);

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MCAOpened(MERCHANT_ID, 1, amount2, FACTOR_FOR_NEW_SWIPES, swipePercentage2);
        ledger.openMCA(MERCHANT_ID, amount2);

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, uint256(amount1) + amount2, "outstandingPrincipal");
        assertEq(merchant.currentTotalSwipePercentage, swipePercentage1 + swipePercentage2, "currentTotalSwipePercentage");
        assertEq(merchant.swipesCounter, 2, "swipesCounter");
        assertEq(merchant.existingHolds, 0, "existingHolds");
        assertEq(merchant.totalRepaidAmount, 0, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 0, "totalPrincipalRepaid");

        uint256 swipe1 = PackedSwipes.packSwipe(0, amount1, amount1, FACTOR_FOR_NEW_SWIPES, swipePercentage1);
        uint256 swipe2 = PackedSwipes.packSwipe(1, amount2, amount2, FACTOR_FOR_NEW_SWIPES, swipePercentage2);
        bytes32 firstHash = keccak256(abi.encode(bytes32(0), swipe1));
        assertEq(merchant.openSwipesHash, keccak256(abi.encode(firstHash, swipe2)), "openSwipesHash");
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
        // The $520 and $1,040 advances repay $14 and $28 per week, respectively.
        ledger.openMCA(MERCHANT_ID, 52_000);
        ledger.openMCA(MERCHANT_ID, 104_000);
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 4_200, "expectedRepaymentAmount");

        uint256[] memory swipes = new uint256[](2);
        swipes[0] = PackedSwipes.packSwipe(0, 52_000, 52_000, FACTOR_FOR_NEW_SWIPES, 2_800_000_000);
        swipes[1] = PackedSwipes.packSwipe(1, 104_000, 104_000, FACTOR_FOR_NEW_SWIPES, 5_600_000_000);

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MerchantRepaid(MERCHANT_ID, 4_200, 3_000, 1_200, 153_000);
        uint256[] memory updatedSwipes = ledger.repay(IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: swipes,
            repayAmount: 4_200,
            isClosureWithWriteoff: false
        }));

        uint256 expectedSwipe1 = PackedSwipes.packSwipe(0, 52_000, 51_000, FACTOR_FOR_NEW_SWIPES, 2_800_000_000);
        uint256 expectedSwipe2 = PackedSwipes.packSwipe(1, 104_000, 102_000, FACTOR_FOR_NEW_SWIPES, 5_600_000_000);
        assertEq(updatedSwipes.length, 2, "swipes.length");
        assertEq(updatedSwipes[0], expectedSwipe1, "updatedSwipe1");
        assertEq(updatedSwipes[1], expectedSwipe2, "updatedSwipe2");
        assertEq(_calculateOutstanding(updatedSwipes), 214_200, "outstandingRepayment");

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, 153_000, "outstandingPrincipal");
        assertEq(merchant.totalRepaidAmount, 4_200, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 3_000, "totalPrincipalRepaid");
        assertEq(merchant.currentTotalSwipePercentage, 8_400_000_000, "currentTotalSwipePercentage");
        bytes32 firstHash = keccak256(abi.encode(bytes32(0), expectedSwipe1));
        assertEq(merchant.openSwipesHash, keccak256(abi.encode(firstHash, expectedSwipe2)), "openSwipesHash");
        assertEq(merchant.swipesCounter, 2, "swipesCounter");
        assertEq(merchant.existingHolds, 0, "existingHolds");
    }

    function test_executeMerchantRepayment_worksNormally_twoSwipesFullRepayment() public {
        ledger.openMCA(MERCHANT_ID, 52_000);
        ledger.openMCA(MERCHANT_ID, 104_000);

        uint256[] memory swipes = new uint256[](2);
        swipes[0] = PackedSwipes.packSwipe(0, 52_000, 52_000, FACTOR_FOR_NEW_SWIPES, 2_800_000_000);
        swipes[1] = PackedSwipes.packSwipe(1, 104_000, 104_000, FACTOR_FOR_NEW_SWIPES, 5_600_000_000);
        uint256 repayAmount = _calculateOutstanding(swipes);
        assertEq(repayAmount, 218_400, "outstandingRepayment");

        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MCAClosed(MERCHANT_ID, 0);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MCAClosed(MERCHANT_ID, 1);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MerchantRepaid(MERCHANT_ID, repayAmount, 156_000, 62_400, 0);
        uint256[] memory updatedSwipes = ledger.repay(IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: swipes,
            repayAmount: repayAmount,
            isClosureWithWriteoff: false
        }));

        assertEq(updatedSwipes.length, 2, "swipes.length");
        assertEq(
            updatedSwipes[0],
            PackedSwipes.packSwipe(0, 52_000, 0, FACTOR_FOR_NEW_SWIPES, 2_800_000_000),
            "updatedSwipe1"
        );
        assertEq(
            updatedSwipes[1],
            PackedSwipes.packSwipe(1, 104_000, 0, FACTOR_FOR_NEW_SWIPES, 5_600_000_000),
            "updatedSwipe2"
        );
        assertEq(_calculateOutstanding(updatedSwipes), 0, "outstandingRepayment");

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, 0, "outstandingPrincipal");
        assertEq(merchant.totalRepaidAmount, repayAmount, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 156_000, "totalPrincipalRepaid");
        assertEq(merchant.currentTotalSwipePercentage, 0, "currentTotalSwipePercentage");
        assertEq(merchant.openSwipesHash, bytes32(0), "openSwipesHash");
        assertEq(merchant.swipesCounter, 2, "swipesCounter");
        assertEq(merchant.existingHolds, 0, "existingHolds");
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 0, "expectedRepaymentAmount");
    }

    function test_executeMerchantRepayment_worksNormallyWithOneSwipeAndWriteoff() public {
        ledger.openMCA(MERCHANT_ID, 52_000);
        uint256[] memory swipes = new uint256[](1);
        swipes[0] = PackedSwipes.packSwipe(0, 52_000, 52_000, FACTOR_FOR_NEW_SWIPES, 2_800_000_000);

        // Repay $10 principal and $4 factor, then write off the remaining $510 principal.
        vm.expectEmit(true, false, false, true, address(ledger));
        emit IStewardsLedger.MCAWriteoff(MERCHANT_ID, 51_000);
        uint256[] memory updatedSwipes = ledger.repay(IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: swipes,
            repayAmount: 1_400,
            isClosureWithWriteoff: true
        }));

        assertEq(updatedSwipes.length, 1, "swipes.length");
        assertEq(
            updatedSwipes[0],
            PackedSwipes.packSwipe(0, 52_000, 51_000, FACTOR_FOR_NEW_SWIPES, 2_800_000_000),
            "updatedSwipe"
        );

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, 0, "outstandingPrincipal");
        assertEq(merchant.totalRepaidAmount, 1_400, "totalRepaidAmount");
        assertEq(merchant.totalPrincipalRepaid, 1_000, "totalPrincipalRepaid");
        assertEq(merchant.currentTotalSwipePercentage, 0, "currentTotalSwipePercentage");
        assertEq(merchant.openSwipesHash, bytes32(0), "openSwipesHash");
        assertEq(merchant.swipesCounter, 1, "swipesCounter");
        assertEq(merchant.existingHolds, 0, "existingHolds");
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 0, "expectedRepaymentAmount");
    }

    function test_executeMerchantRepayment_failsWithInvalidSwipesArray() public {
        ledger.openMCA(MERCHANT_ID, 52_000);
        ledger.openMCA(MERCHANT_ID, 104_000);
        IStewardsLedger.Merchant memory merchantBefore = ledger.getMerchant(MERCHANT_ID);

        // Both swipes are valid individually, but reversing their order invalidates the hash.
        uint256[] memory swipes = new uint256[](2);
        swipes[0] = PackedSwipes.packSwipe(1, 104_000, 104_000, FACTOR_FOR_NEW_SWIPES, 5_600_000_000);
        swipes[1] = PackedSwipes.packSwipe(0, 52_000, 52_000, FACTOR_FOR_NEW_SWIPES, 2_800_000_000);

        vm.expectRevert(bytes("StewardsLedger: Invalid open swipes"));
        ledger.repay(IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: swipes,
            repayAmount: 4_200,
            isClosureWithWriteoff: false
        }));
        assertEq(abi.encode(ledger.getMerchant(MERCHANT_ID)), abi.encode(merchantBefore), "merchantUnchanged");
    }

    function test_executeMerchantRepayment_failsWithRepayAmountNotEqualPrincipalPlusFactor() public {
        ledger.openMCA(MERCHANT_ID, 52_000);
        IStewardsLedger.Merchant memory merchantBefore = ledger.getMerchant(MERCHANT_ID);
        uint256[] memory swipes = new uint256[](1);
        swipes[0] = PackedSwipes.packSwipe(0, 52_000, 52_000, FACTOR_FOR_NEW_SWIPES, 2_800_000_000);
        uint256 repayAmount = _calculateOutstanding(swipes) + 1;

        // The extra cent cannot be allocated to principal or factor after the swipe is fully repaid.
        vm.expectRevert(bytes("StewardsLedger: Invalid repayAmount"));
        ledger.repay(IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: swipes,
            repayAmount: repayAmount,
            isClosureWithWriteoff: false
        }));
        assertEq(abi.encode(ledger.getMerchant(MERCHANT_ID)), abi.encode(merchantBefore), "merchantUnchanged");
    }

    // =========================================================
    // ============       view functions               =========
    // =========================================================

    function test_getExpectedRepaymentAmount() public {
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 0, "noSwipes");

        ledger.openMCA(MERCHANT_ID, 52_000);
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 1_400, "belowMaxPercentage");

        // Cap repayments at 0.1% of the $5,000 weekly revenue, or $5.
        ledger.configureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            1_000_000_000,
            FACTOR_FOR_NEW_SWIPES,
            true
        );
        assertEq(ledger.getExpectedRepaymentAmount(MERCHANT_ID), 500, "cappedAtMaxPercentage");
    }

    function test_calculateCreditLimit() public {
        // $5,000 weekly revenue * 5% * 52 weeks / 1.4, rounded down to cents.
        assertEq(ledger.calculateCreditLimit(MERCHANT_ID), 928_571, "initialCreditLimit");

        ledger.configureMerchant(MERCHANT_ID, 750_000, 100_000_000_000, 1_200_000_000_000, true);
        // $7,500 weekly revenue * 10% * 52 weeks / 1.2 = $32,500.
        assertEq(ledger.calculateCreditLimit(MERCHANT_ID), 3_250_000, "updatedCreditLimit");
    }

    function test_calculateAvailableSpend() public {
        assertEq(ledger.calculateAvailableSpend(MERCHANT_ID), 928_571, "unusedCreditLimit");

        ledger.openMCA(MERCHANT_ID, 52_000);
        assertEq(ledger.calculateAvailableSpend(MERCHANT_ID), 876_571, "afterSwipe");

        ledger.placeHold(MERCHANT_ID, bytes32(0), 10_000);
        assertEq(ledger.calculateAvailableSpend(MERCHANT_ID), 866_571, "afterHold");

        ledger.placeHold(MERCHANT_ID, bytes32(0), 866_571);
        assertEq(ledger.calculateAvailableSpend(MERCHANT_ID), 0, "atCreditLimit");

        ledger.placeHold(MERCHANT_ID, bytes32(0), 1);
        assertEq(ledger.calculateAvailableSpend(MERCHANT_ID), 0, "aboveCreditLimit");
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
