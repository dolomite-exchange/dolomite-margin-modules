// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test } from "forge-std/Test.sol";

import { StewardsLedgerHandler } from "./StewardsLedgerHandler.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";
import { MockStewardsLedger } from "../../../contracts/test/MockStewardsLedger.sol";


contract StewardsLedgerSingleMerchantInvariants is Test {
    uint256 internal constant MERCHANT_ID = 0;

    // All ledger amounts are in cents.
    uint256 internal constant VERIFIED_WEEKLY_REVENUE = 500_000; // $5,000
    uint256 internal constant MAX_SPECIFIED_PERCENTAGE = 500_000; // 5%
    uint32 internal constant FACTOR_FOR_NEW_SWIPES = 14_000_000; // 1.4x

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
        for (uint256 i; i < swipes.length; ++i) {
            totalOutstandingPrincipal += PackedSwipes.getPrincipalOutstanding(swipes[i]);
        }

        assertEq(
            totalOutstandingPrincipal,
            ledger.getMerchant(MERCHANT_ID).outstandingPrincipal,
            "Open swipes outstanding principal must equal merchant outstanding principal"
        );
    }
}
