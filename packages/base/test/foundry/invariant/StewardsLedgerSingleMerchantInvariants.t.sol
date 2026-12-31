// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test } from "forge-std/Test.sol";

import { StewardsLedgerHandler } from "./StewardsLedgerHandler.sol";
import { IStewardsLedger } from "../../../contracts/rain/interfaces/IStewardsLedger.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";
import { MockStewardsLedger } from "../../../contracts/test/MockStewardsLedger.sol";


contract StewardsLedgerSingleMerchantInvariants is Test {
    uint256 internal constant MERCHANT_ID = 0;

    // All ledger amounts are in cents.
    uint256 internal constant VERIFIED_WEEKLY_REVENUE = 500_000; // $5,000
    uint256 internal constant MAX_SPECIFIED_PERCENTAGE = 50_000_000_000; // 5%
    uint48 internal constant FACTOR_FOR_NEW_SWIPES = 1_400_000_000_000; // 1.4x

    MockStewardsLedger internal ledger;
    StewardsLedgerHandler internal handler;

    function setUp() public {
        ledger = new MockStewardsLedger();
        handler = new StewardsLedgerHandler(ledger, MERCHANT_ID);
        ledger.configureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            MAX_SPECIFIED_PERCENTAGE,
            FACTOR_FOR_NEW_SWIPES,
            true
        );

        // Only the handler may mutate the ledger during an invariant sequence.
        targetContract(address(handler));
    }

    function invariant_sumOpenSwipesOutstandingPrincipalEqualsMerchantOutstandingPrincipal() public view {
        uint256[] memory swipes = handler.getSwipes();
        uint256 totalOutstandingPrincipal;
        uint256 totalSwipePercentage;
        for (uint256 i; i < swipes.length; ++i) {
            totalOutstandingPrincipal += PackedSwipes.getPrincipalOutstanding(swipes[i]);
            totalSwipePercentage += PackedSwipes.getSwipePercentage(swipes[i]);
        }

        assertEq(
            totalSwipePercentage,
            ledger.getMerchant(MERCHANT_ID).currentTotalSwipePercentage,
            "Open swipes swipe percentage must equal merchant current total swipe percentage"
        );
        assertEq(
            totalOutstandingPrincipal,
            ledger.getMerchant(MERCHANT_ID).outstandingPrincipal,
            "Open swipes outstanding principal must equal merchant outstanding principal"
        );
    }

    function invariant_totalRepaidDoesNotExceedOriginalRepaymentLimit() public view {
        assertLe(
            ledger.getMerchant(MERCHANT_ID).totalRepaidAmount,
            handler.allOpenedPrincipal() + handler.allOpenedFactor(),
            "Total repaid must not exceed the original swipe calculations"
        );
    }

    function afterInvariant() public {
        uint256 repaymentAmount = handler.calculateOutstanding();
        if (repaymentAmount != 0) {
            handler.repayRandomAmount(repaymentAmount);
        }

        IStewardsLedger.Merchant memory merchant = ledger.getMerchant(MERCHANT_ID);
        assertEq(handler.swipesLength(), 0, "All swipes must be closed");
        assertEq(merchant.outstandingPrincipal, 0, "Outstanding principal must be cleared");
        assertEq(merchant.existingHolds, 0, "Existing holds must be cleared");
        assertEq(merchant.currentTotalSwipePercentage, 0, "Swipe percentage must be cleared");
        assertEq(merchant.openSwipesHash, bytes32(0), "Open swipes hash must be cleared");

        invariant_totalRepaidDoesNotExceedOriginalRepaymentLimit();
        assertEq(merchant.totalPrincipalRepaid, handler.allOpenedPrincipal(), "All principal must be repaid");
    }
}
