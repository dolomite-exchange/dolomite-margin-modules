// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { DolomiteForkTest } from "../DolomiteForkTest.sol";
import { StewardsRainAuthRouterHandler } from "./StewardsRainAuthRouterHandler.sol";

import { AccountActionLib } from "../../../contracts/lib/AccountActionLib.sol";
import { IDolomiteStructs } from "../../../contracts/protocol/interfaces/IDolomiteStructs.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";
import { StewardsRainAuthRouter } from "../../../contracts/rain/StewardsRainAuthRouter.sol";


contract StewardsRainAuthRouterSingleMerchantInvariants is DolomiteForkTest {
    uint256 internal constant MERCHANT_ID = 0;
    uint256 internal constant STEWARDS_VAULT_ACCOUNT_NUMBER = 0;

    // Merchant ledger amounts use cents; fixture funding uses six-decimal USDC units.
    uint256 internal constant VERIFIED_WEEKLY_REVENUE = 500_000; // $5,000
    uint256 internal constant MAX_SPECIFIED_PERCENTAGE = 500_000; // 5%
    uint32 internal constant FACTOR_FOR_NEW_SWIPES = 14_000_000; // 1.4x
    uint256 internal constant VAULT_FUNDING_WEI = 10_000_000 * 1e6;
    uint256 internal constant PAYER_FUNDING_WEI = 100_000_000 * 1e6;

    StewardsRainAuthRouter internal router;
    StewardsRainAuthRouterHandler internal handler;
    uint256 internal usdcMarketId;
    address internal stewardsVaultOwner;
    address internal rainFloat;
    address internal repaymentPayer;

    function setUp() public override {
        super.setUp();

        stewardsVaultOwner = alice;
        rainFloat = bob;
        repaymentPayer = charlie;
        usdcMarketId = dolomiteMargin.getMarketIdByTokenAddress(address(usdc));

        router = new StewardsRainAuthRouter(usdcMarketId, address(dolomiteRegistry), address(dolomiteMargin));
        handler = new StewardsRainAuthRouterHandler(router, MERCHANT_ID, repaymentPayer, dolomiteOwner);
        router.initialize(address(handler), rainFloat, stewardsVaultOwner, STEWARDS_VAULT_ACCOUNT_NUMBER);

        vm.startPrank(dolomiteOwner);
        dolomiteMargin.ownerSetGlobalOperator(address(router), true);
        // Keep market supply caps from limiting fixture funding and ledger repayment sequences.
        dolomiteMargin.ownerSetMaxWei(usdcMarketId, 0);
        router.ownerConfigureMerchant(
            MERCHANT_ID,
            VERIFIED_WEEKLY_REVENUE,
            MAX_SPECIFIED_PERCENTAGE,
            FACTOR_FOR_NEW_SWIPES,
            true
        );
        vm.stopPrank();

        deal(address(usdc), stewardsVaultOwner, VAULT_FUNDING_WEI);
        vm.startPrank(stewardsVaultOwner);
        usdc.approve(address(dolomiteMargin), VAULT_FUNDING_WEI);
        AccountActionLib.deposit(
            dolomiteMargin,
            stewardsVaultOwner,
            stewardsVaultOwner,
            STEWARDS_VAULT_ACCOUNT_NUMBER,
            usdcMarketId,
            IDolomiteStructs.AssetAmount({
                sign: true,
                denomination: IDolomiteStructs.AssetDenomination.Wei,
                ref: IDolomiteStructs.AssetReference.Delta,
                value: VAULT_FUNDING_WEI
            })
        );
        vm.stopPrank();

        deal(address(usdc), repaymentPayer, PAYER_FUNDING_WEI);
        vm.prank(repaymentPayer);
        usdc.approve(address(router), type(uint256).max);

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
            router.getMerchant(MERCHANT_ID).outstandingPrincipal,
            "Open swipes outstanding principal must equal merchant outstanding principal"
        );
    }
}
