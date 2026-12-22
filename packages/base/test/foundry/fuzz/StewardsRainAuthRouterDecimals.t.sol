// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { StewardsRainAuthRouterSingleMerchantInvariants } from "../invariant/StewardsRainAuthRouterSingleMerchantInvariants.t.sol";
import { IERC20WithAuthorization } from "../../../contracts/interfaces/IERC20WithAuthorization.sol";
import { IStewardsLedger } from "../../../contracts/rain/interfaces/IStewardsLedger.sol";
import { IStewardsRainAuthRouter } from "../../../contracts/rain/interfaces/IStewardsRainAuthRouter.sol";
import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";


contract StewardsRainAuthRouterDecimalsTest is StewardsRainAuthRouterSingleMerchantInvariants {
    function test_oneCentSwipeAndRepayment() public {
        uint256 floatBalanceBefore = usdc.balanceOf(rainFloat);
        uint256 payerBalanceBefore = usdc.balanceOf(repaymentPayer);

        handler.createAndSettleSwipe(1);

        assertEq(usdc.balanceOf(rainFloat) - floatBalanceBefore, 10_000);
        assertEq(router.getMerchant(MERCHANT_ID).outstandingPrincipal, 1);

        uint256 marginBalanceBefore = usdc.balanceOf(address(dolomiteMargin));
        handler.repayRandomAmount(1);

        assertEq(payerBalanceBefore - usdc.balanceOf(repaymentPayer), 10_000);
        assertEq(usdc.balanceOf(address(dolomiteMargin)) - marginBalanceBefore, 10_000);
        assertEq(usdc.balanceOf(address(router)), 0);
        assertEq(usdc.allowance(address(router), address(dolomiteMargin)), 0);
        assertEq(router.getMerchant(MERCHANT_ID).outstandingPrincipal, 0);
        assertEq(handler.swipesLength(), 0);
    }

    function test_expectedRepaymentUsesUsdcDecimals() public {
        handler.createAndSettleSwipe(10_000); // $100
        assertEq(usdc.balanceOf(rainFloat), 100 * 1e6);
        assertEq(router.getExpectedRepaymentAmount(MERCHANT_ID), 269); // $2.69

        uint256 payerBalanceBefore = usdc.balanceOf(repaymentPayer);
        uint256 marginBalanceBefore = usdc.balanceOf(address(dolomiteMargin));
        handler.repayExpectedAmount();

        assertEq(payerBalanceBefore - usdc.balanceOf(repaymentPayer), 2_690_000);
        assertEq(usdc.balanceOf(address(dolomiteMargin)) - marginBalanceBefore, 2_690_000);
        assertEq(usdc.balanceOf(address(router)), 0);
        assertEq(usdc.allowance(address(router), address(dolomiteMargin)), 0);
        assertEq(router.getMerchant(MERCHANT_ID).outstandingPrincipal, 9_808);
    }

    function test_batchRepaymentUsesAggregateUsdcAmount() public {
        // A 1x factor makes both swipes fully repayable for their original cent amounts.
        uint32 factor = router.ONE_FACTOR_BPS();
        handler.updateFactorForNewSwipes(factor);
        handler.createAndSettleSwipe(10_000);
        vm.prank(dolomiteOwner);
        router.ownerConfigureMerchant(1, VERIFIED_WEEKLY_REVENUE, MAX_SPECIFIED_PERCENTAGE, factor, true);

        bytes32 authId = keccak256("second merchant swipe");
        vm.startPrank(address(handler));
        router.fundAuth(authId, 1, 1, bytes32(0));
        router.settleTransaction(authId, 1, 1, bytes32(0));
        vm.stopPrank();

        IStewardsLedger.MerchantRepaymentInfo[] memory infos =
            new IStewardsLedger.MerchantRepaymentInfo[](2);
        infos[0] = IStewardsLedger.MerchantRepaymentInfo({
            merchantId: MERCHANT_ID,
            swipes: handler.getSwipes(),
            repayAmount: 10_000,
            isClosureWithWriteoff: false
        });
        uint256[] memory secondSwipes = new uint256[](1);
        secondSwipes[0] = PackedSwipes.packSwipe(0, 1, 1, router.ONE_FACTOR_BPS(), 0);
        infos[1] = IStewardsLedger.MerchantRepaymentInfo({
            merchantId: 1,
            swipes: secondSwipes,
            repayAmount: 1,
            isClosureWithWriteoff: false
        });

        IStewardsRainAuthRouter.RepaymentAuthParams memory authParams;
        authParams.from = repaymentPayer;

        // Isolate decimal conversion from signature validation: supply the tokens and mock only the authorization call.
        uint256 repaymentWei = 100_010_000; // $100.01
        vm.prank(repaymentPayer);
        usdc.transfer(address(router), repaymentWei);
        bytes memory authorizationCall = abi.encodeWithSelector(
            IERC20WithAuthorization.receiveWithAuthorization.selector,
            repaymentPayer,
            address(router),
            repaymentWei
        );
        vm.mockCall(address(usdc), authorizationCall, bytes(""));
        vm.expectCall(address(usdc), authorizationCall);

        uint256 marginBalanceBefore = usdc.balanceOf(address(dolomiteMargin));
        router.repayBatch(1, authParams, infos);

        assertEq(usdc.balanceOf(address(dolomiteMargin)) - marginBalanceBefore, repaymentWei);
        assertEq(usdc.balanceOf(address(router)), 0);
        assertEq(usdc.allowance(address(router), address(dolomiteMargin)), 0);
        assertEq(router.getMerchant(MERCHANT_ID).outstandingPrincipal, 0);
        assertEq(router.getMerchant(1).outstandingPrincipal, 0);
        assertTrue(router.isBatchProcessed(1));
    }
}
