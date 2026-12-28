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
    uint256 private constant PRINCIPAL_OFFSET = 88;
    uint256 private constant FACTOR_RATE_OFFSET = 152;
    uint256 private constant SWIPE_PERCENTAGE_OFFSET = 184;

    uint256 private constant UINT64_MASK = type(uint64).max;
    uint256 private constant UINT32_MASK = type(uint32).max;


    /**
     * struct Swipe {
     *   uint24 swipeId;
     *   uint64 amount;
     *   uint64 principalOutstanding;
     *   uint32 factorRate;
     *   uint32 swipePercentage;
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
    ) internal pure returns (uint64) {
        return uint64(_packed >> AMOUNT_OFFSET);
    }

    function getPrincipalOutstanding(
        uint256 _packed
    ) internal pure returns (uint64) {
        return uint64(_packed >> PRINCIPAL_OFFSET);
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

    // ========================================================
    // ======================= Setters ========================
    // ========================================================

    function setPrincipalOutstanding(
        uint256 _packed,
        uint64 _principalOutstanding
    ) internal pure returns (uint256) {
        return (_packed & ~(UINT64_MASK << PRINCIPAL_OFFSET)) | (uint256(_principalOutstanding) << PRINCIPAL_OFFSET);
    }

    function decreasePrincipalOutstanding(
        uint256 _packed,
        uint256 _amount
    ) internal pure returns (uint256) {
        return setPrincipalOutstanding(_packed, uint64(getPrincipalOutstanding(_packed) - _amount));
    }

    function packSwipe(
        uint24 _swipeId,
        uint64 _amount,
        uint64 _principalOutstanding,
        uint32 _factorRate,
        uint32 _swipePercentage
    ) internal pure returns (uint256) {
        return (uint256(_swipeId) << SWIPE_ID_OFFSET)
            | (uint256(_amount) << AMOUNT_OFFSET)
            | (uint256(_principalOutstanding) << PRINCIPAL_OFFSET)
            | (uint256(_factorRate) << FACTOR_RATE_OFFSET)
            | (uint256(_swipePercentage) << SWIPE_PERCENTAGE_OFFSET);
    }
}
