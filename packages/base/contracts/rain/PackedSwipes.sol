// SPDX-License-Identifier: GPL-3.0-or-later
/*

    Copyright 2026 Dolomite

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program.  If not, see <http://www.gnu.org/licenses/>.

*/

pragma solidity ^0.8.9;


/**
 * @title   PackedSwipes
 * @author  Dolomite
 *
 * @notice  Library to help with packing and unpacked swipes in StewardsRainAuthRouter
 */
library PackedSwipes {

    // ========================================================
    // ====================== Constants =======================
    // ========================================================

    bytes32 private constant _FILE = "PackedSwipes";

    uint256 private constant SWIPE_ID_OFFSET = 0;
    uint256 private constant AMOUNT_OFFSET = 24;
    uint256 private constant PRINCIPAL_OFFSET = 72;
    uint256 private constant FACTOR_OUTSTANDING_OFFSET = 120;
    uint256 private constant FACTOR_RATE_OFFSET = 168;
    uint256 private constant SWIPE_PERCENTAGE_OFFSET = 200;
    uint256 private constant DISCOUNT_APPLIED_OFFSET = 232;

    uint256 private constant UINT48_MASK = type(uint48).max;
    uint256 private constant UINT32_MASK = type(uint32).max;
    uint256 private constant DISCOUNT_APPLIED_MASK = 1 << DISCOUNT_APPLIED_OFFSET;


    /**
     * struct Swipe {
     *   uint24 swipeId;
     *   uint48 amount;
     *   uint48 principalOutstanding;
     *   uint48 factorOutstanding;
     *   uint32 factorRate;
     *   uint32 swipePercentage;
     *   bool discountApplied;
     * }
     */

    // ========================================================
    // ======================= Getters ========================
    // ========================================================

    function getSwipeId(
        uint256 _packed
    ) internal pure returns (uint24) {
        return uint24(_packed >> SWIPE_ID_OFFSET);
    }

    function getAmount(
        uint256 _packed
    ) internal pure returns (uint48) {
        return uint48(_packed >> AMOUNT_OFFSET);
    }

    function getPrincipalOutstanding(
        uint256 _packed
    ) internal pure returns (uint48) {
        return uint48(_packed >> PRINCIPAL_OFFSET);
    }

    function getFactorOutstanding(
        uint256 _packed
    ) internal pure returns (uint48) {
        return uint48(_packed >> FACTOR_OUTSTANDING_OFFSET);
    }

    function getFactorRate(
        uint256 _packed
    ) internal pure returns (uint32) {
        return uint32(_packed >> FACTOR_RATE_OFFSET);
    }

    function getSwipePercentage(
        uint256 _packed
    ) internal pure returns (uint32) {
        return uint32(_packed >> SWIPE_PERCENTAGE_OFFSET);
    }

    function getDiscountApplied(
        uint256 _packed
    ) internal pure returns (bool) {
        return (_packed & DISCOUNT_APPLIED_MASK) != 0;
    }

    // ========================================================
    // ======================= Setters ========================
    // ========================================================

    function setPrincipalOutstanding(
        uint256 _packed,
        uint48 _principalOutstanding
    ) internal pure returns (uint256) {
        return (_packed & ~(UINT48_MASK << PRINCIPAL_OFFSET)) | (uint256(_principalOutstanding) << PRINCIPAL_OFFSET);
    }

    function setFactorOutstanding(
        uint256 _packed,
        uint48 _factorOutstanding
    ) internal pure returns (uint256) {
        return (_packed & ~(UINT48_MASK << FACTOR_OUTSTANDING_OFFSET))
            | (uint256(_factorOutstanding) << FACTOR_OUTSTANDING_OFFSET);
    }

    function setDiscountApplied(
        uint256 _packed,
        bool _discountApplied
    ) internal pure returns (uint256) {
        return _discountApplied ? _packed | DISCOUNT_APPLIED_MASK : _packed & ~DISCOUNT_APPLIED_MASK;
    }

    function decreasePrincipalOutstanding(
        uint256 _packed,
        uint256 _amount
    ) internal pure returns (uint256) {
        return setPrincipalOutstanding(_packed, uint48(getPrincipalOutstanding(_packed) - _amount));
    }

    function decreaseFactorOutstanding(
        uint256 _packed,
        uint256 _amount
    ) internal pure returns (uint256) {
        return setFactorOutstanding(_packed, uint48(getFactorOutstanding(_packed) - _amount));
    }

    function packSwipe(
        uint24 _swipeId,
        uint48 _amount,
        uint48 _principalOutstanding,
        uint48 _factorOutstanding,
        uint32 _factorRate,
        uint32 _swipePercentage
    ) internal pure returns (uint256) {
        return (uint256(_swipeId) << SWIPE_ID_OFFSET)
            | (uint256(_amount) << AMOUNT_OFFSET)
            | (uint256(_principalOutstanding) << PRINCIPAL_OFFSET)
            | (uint256(_factorOutstanding) << FACTOR_OUTSTANDING_OFFSET)
            | (uint256(_factorRate) << FACTOR_RATE_OFFSET)
            | (uint256(_swipePercentage) << SWIPE_PERCENTAGE_OFFSET);
    }
}
