// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test, Vm } from "forge-std/Test.sol";
import { console2 } from "forge-std/console2.sol";

import { IStewardsLedger } from "../../../contracts/rain/interfaces/IStewardsLedger.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";
import { MockStewardsLedger } from "../../../contracts/test/MockStewardsLedger.sol";


contract StewardsLedgerTest is Test {
    uint256 internal constant MERCHANT_ID = 0;

    // Ledger expects 6 decimals
    uint256 internal constant VERIFIED_WEEKLY_REVENUE = 5_000_000_000; // $5,000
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

    function test_configureMerchantNewMerchant() public {
        uint256 merchantId = MERCHANT_ID + 1;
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

    function test_openMCAOneCent() public {
        uint64 oneCent = 1;
        uint48 expectedSwipePercentage = 53_846; // 1 * 1_400_000_000_000 / (5_000_000_000 * 52).
        ledger.openMCA(MERCHANT_ID, oneCent);

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(merchant.outstandingPrincipal, oneCent);
        assertEq(merchant.existingHolds, 0);
        assertEq(merchant.swipesCounter, 1);
        assertEq(merchant.currentTotalSwipePercentage, expectedSwipePercentage);

        uint256 swipe = PackedSwipes.packSwipe(0, oneCent, oneCent, FACTOR_FOR_NEW_SWIPES, expectedSwipePercentage);
        assertEq(merchant.openSwipesHash, keccak256(abi.encode(bytes32(0), swipe)));
    }

    function test_openMCAOneDollar(uint256 _weeklyRevenue) public {
        _weeklyRevenue = bound(_weeklyRevenue, 100 * 1e6, 1_000_000 * 1e6);
        uint48 base = ledger.ONE_FACTOR_BPS();
        ledger.configureMerchant(MERCHANT_ID, _weeklyRevenue, base, base, true);
        ledger.openMCA(MERCHANT_ID, 1e6);

        assertGt(ledger.getMerchant(MERCHANT_ID).currentTotalSwipePercentage, 0);
        // At a 1x factor, a $1 swipe should repay $1 / 52 each week,
        // with at most one amount unit lost to percentage rounding in this revenue range.
        assertApproxEqAbs(ledger.getExpectedRepaymentAmount(MERCHANT_ID), uint256(1e6) / 52, 1);
    }
}
