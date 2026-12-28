// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { Test, stdError } from "forge-std/Test.sol";

import { PackedSwipes } from "../../../contracts/rain/PackedSwipes.sol";


contract PackedSwipesTest is Test {
    using PackedSwipes for uint256;

    function test_packSwipe(
        uint24 _swipeId,
        uint64 _amount,
        uint64 _principalOutstanding,
        uint32 _factorRate,
        uint32 _swipePercentage
    ) public pure {
        uint256 packed = PackedSwipes.packSwipe(
            _swipeId,
            _amount,
            _principalOutstanding,
            _factorRate,
            _swipePercentage
        );

        // Check the byte layout independently of the library's offsets and getters.
        uint256 expected = uint256(bytes32(abi.encodePacked(
            uint40(0), _swipePercentage, _factorRate, _principalOutstanding, _amount, _swipeId
        )));
        assertEq(packed, expected);
        assertEq(packed.getSwipeId(), _swipeId);
        assertEq(packed.getAmount(), _amount);
        assertEq(packed.getPrincipalOutstanding(), _principalOutstanding);
        assertEq(packed.getFactorRate(), _factorRate);
        assertEq(packed.getSwipePercentage(), _swipePercentage);
    }

    function test_setPrincipalOutstandingPreservesOtherFields(uint256 _packed, uint64 _principal) public pure {
        uint256 updated = _packed.setPrincipalOutstanding(_principal);

        assertEq(updated.getPrincipalOutstanding(), _principal);
        assertEq(updated.getSwipeId(), _packed.getSwipeId());
        assertEq(updated.getAmount(), _packed.getAmount());
        assertEq(updated.getFactorRate(), _packed.getFactorRate());
        assertEq(updated.getSwipePercentage(), _packed.getSwipePercentage());
        assertEq(updated >> 216, _packed >> 216);
    }

    function test_decreasePrincipalOutstanding(uint256 _packed, uint256 _amountSeed) public pure {
        uint256 principalOutstanding = _packed.getPrincipalOutstanding();
        uint256 amount = bound(_amountSeed, 0, principalOutstanding);
        uint256 updated = _packed.decreasePrincipalOutstanding(amount);

        assertEq(updated.getPrincipalOutstanding(), principalOutstanding - amount);
        assertEq(updated.getSwipeId(), _packed.getSwipeId());
        assertEq(updated.getAmount(), _packed.getAmount());
        assertEq(updated.getFactorRate(), _packed.getFactorRate());
        assertEq(updated.getSwipePercentage(), _packed.getSwipePercentage());
        assertEq(updated >> 216, _packed >> 216);

        // Exercise both repayment boundaries for every generated swipe.
        assertEq(_packed.decreasePrincipalOutstanding(0), _packed);
        assertEq(_packed.decreasePrincipalOutstanding(principalOutstanding).getPrincipalOutstanding(), 0);
    }

    function test_decreasePrincipalOutstandingRevertsOnUnderflow() public {
        uint256 packed = PackedSwipes.packSwipe(0, type(uint64).max, type(uint64).max, 0, 0);
        vm.expectRevert(stdError.arithmeticError);
        this.decreasePrincipalOutstanding(packed, uint256(type(uint64).max) + 1);
    }

    function decreasePrincipalOutstanding(uint256 _packed, uint256 _amount) external pure returns (uint256) {
        return _packed.decreasePrincipalOutstanding(_amount);
    }
}
