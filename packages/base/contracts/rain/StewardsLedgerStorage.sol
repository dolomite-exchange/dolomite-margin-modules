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

import { Require } from "../protocol/lib/Require.sol";

contract StewardsLedgerStorage {

    // ========================================================
    // ====================== Constants =======================
    // ========================================================

    bytes32 private constant _FILE = "StewardsLedgerStorage";

    uint32 public constant BASE = 10_000_000;

    struct Merchant {
        uint256 verifiedWeeklyRevenue;
        uint256 maxSpecifiedPercentage;
        uint256 factorForNewSwipes;

        uint256 outstandingPrincipal;
        uint256 totalRepaidAmount;
        uint256 totalSwipePercentage;

        uint256 numOpenSwipes;
        // Equals merchantToSwipes[merchantId].length when every swipe is closed.
        uint256 firstOpenSwipe;

        bool enabled;
    }

    struct Swipe {
        uint24 index;
        uint64 amount;
        uint64 principalOutstanding;
        uint32 factorRate;
        uint32 swipePercentage;
        bool isClosed;
    }

    uint256 merchantCounter;
    mapping(uint256 => Merchant) idToMerchant;
    mapping(uint256 => Swipe[]) merchantToSwipes;

    // ========================================================
    // ===================== Admin Functions ==================
    // ========================================================

    function ownerAddMerchant(
        uint256 _verifiedWeeklyRevenue,
        uint256 _maxSpecifiedPercentage,
        uint256 _factorForNewSwipes
    ) external {
        Merchant storage merchant = idToMerchant[merchantCounter++];

        merchant.verifiedWeeklyRevenue = _verifiedWeeklyRevenue;
        merchant.maxSpecifiedPercentage = _maxSpecifiedPercentage;
        merchant.factorForNewSwipes = _factorForNewSwipes;
        merchant.enabled = true;
    }

    function ownerSetVerifiedWeeklyRevenue(
        uint256 _merchantId,
        uint256 _verifiedWeeklyRevenue
    ) external {
        idToMerchant[_merchantId].verifiedWeeklyRevenue = _verifiedWeeklyRevenue;
    }

    // ========================================================
    // ================== External Functions ==================
    // ========================================================

    function authorizeSwipe(uint256 _merchantId, uint256 _amount) external {
        Merchant storage merchant = idToMerchant[_merchantId];

        Require.that(
            merchant.outstandingPrincipal + _amount <= calculateCreditLimit(_merchantId),
            _FILE,
            "Insufficient credit limit"
        );
        merchant.outstandingPrincipal += _amount;

        uint256 newSwipePercentage = calculateSwipePercentage(
            _amount,
            merchant.factorForNewSwipes,
            merchant.verifiedWeeklyRevenue
        );

        // @todo safe casts
        Swipe storage swipe = merchantToSwipes[_merchantId].push();
        swipe.index = uint24(merchantToSwipes[_merchantId].length - 1);
        swipe.amount = uint64(_amount);
        swipe.principalOutstanding = uint64(_amount);
        swipe.factorRate = uint32(merchant.factorForNewSwipes);
        swipe.swipePercentage = uint32(newSwipePercentage);
        swipe.isClosed = false;

        merchant.totalSwipePercentage += newSwipePercentage;
        merchant.numOpenSwipes++;
    }

    function repay(uint256 _merchantId, uint256 _repayAmount) external {
        if (_repayAmount == 0) return;

        Merchant storage merchant = idToMerchant[_merchantId];
        Swipe[] storage swipes = merchantToSwipes[_merchantId];
        uint256 numSwipes = swipes.length;
        uint256 totalPrincipalRepaid;
        uint256 totalFactorRepaid;

        // Apply the standard payment to each open swipe, starting at the first open index.
        for (uint256 i = merchant.firstOpenSwipe; i < numSwipes && _repayAmount > 0; ++i) {
            Swipe storage swipe = swipes[i];
            if (swipe.isClosed) continue;

            uint256 expectedPaymentAmount = merchant.verifiedWeeklyRevenue * swipe.swipePercentage / BASE;
            uint256 principalPortion = expectedPaymentAmount * BASE / swipe.factorRate;

            if (_repayAmount >= expectedPaymentAmount && swipe.principalOutstanding >= principalPortion) {
                swipe.principalOutstanding -= uint64(principalPortion);
                totalPrincipalRepaid += principalPortion;
                totalFactorRepaid += expectedPaymentAmount - principalPortion;
                _repayAmount -= expectedPaymentAmount;

                if (swipe.principalOutstanding == 0) {
                    _closeSwipe(merchant, swipe);
                }
            } else if (_repayAmount >= expectedPaymentAmount && swipe.principalOutstanding < principalPortion) {
                uint256 paymentAmount = swipe.principalOutstanding * swipe.factorRate / BASE;

                _repayAmount -= paymentAmount;
                totalPrincipalRepaid += swipe.principalOutstanding;
                totalFactorRepaid += paymentAmount - swipe.principalOutstanding;
                swipe.principalOutstanding = 0;
                _closeSwipe(merchant, swipe);
            } else {
                // The amount left is less than the expected payment. This is an underpayment.
                assert(_repayAmount < expectedPaymentAmount);

                uint256 principalAmount = _repayAmount * BASE / swipe.factorRate;
                if (principalAmount >= swipe.principalOutstanding) {
                    uint256 paymentAmount = swipe.principalOutstanding * swipe.factorRate / BASE;

                    _repayAmount -= paymentAmount;
                    totalPrincipalRepaid += swipe.principalOutstanding;
                    totalFactorRepaid += paymentAmount - swipe.principalOutstanding;
                    swipe.principalOutstanding = 0;
                    _closeSwipe(merchant, swipe);
                } else {
                    totalPrincipalRepaid += principalAmount;
                    totalFactorRepaid += _repayAmount - principalAmount;
                    _repayAmount = 0;
                    swipe.principalOutstanding -= uint64(principalAmount);
                }
            }
        }

        // Apply any overpayment to the oldest remaining open swipes.
        uint256 cursor = merchant.firstOpenSwipe;
        while (_repayAmount > 0 && cursor < numSwipes) {
            Swipe storage swipe = swipes[cursor++];
            if (swipe.isClosed) continue;

            uint256 paymentToClose = swipe.principalOutstanding * swipe.factorRate / BASE;
            if (_repayAmount >= paymentToClose) {
                totalPrincipalRepaid += swipe.principalOutstanding;
                totalFactorRepaid += paymentToClose - swipe.principalOutstanding;
                swipe.principalOutstanding = 0;
                _closeSwipe(merchant, swipe);
                _repayAmount -= paymentToClose;
            } else {
                uint256 principalAmount = _repayAmount * BASE / swipe.factorRate;
                totalPrincipalRepaid += principalAmount;
                totalFactorRepaid += _repayAmount - principalAmount;
                swipe.principalOutstanding -= uint64(principalAmount);
                _repayAmount = 0;
            }
        }

        Require.that(
            _repayAmount == 0,
            _FILE,
            "Repayment exceeds balance"
        );

        merchant.outstandingPrincipal -= totalPrincipalRepaid;
        merchant.totalRepaidAmount += totalPrincipalRepaid + totalFactorRepaid;

        cursor = merchant.firstOpenSwipe;
        while (cursor < numSwipes && swipes[cursor].isClosed) {
            ++cursor;
        }
        merchant.firstOpenSwipe = cursor;
    }

    function _closeSwipe(Merchant storage _merchant, Swipe storage _swipe) internal {
        _swipe.isClosed = true;
        _merchant.numOpenSwipes--;
        _merchant.totalSwipePercentage -= _swipe.swipePercentage;
    }

    // ========================================================
    // ===================== View Functions ===================
    // ========================================================

    function getMerchant(uint256 _merchantId) external view returns (Merchant memory) {
        return idToMerchant[_merchantId];
    }

    function getSwipe(uint256 _merchantId, uint256 _swipeIndex) external view returns (Swipe memory) {
        return merchantToSwipes[_merchantId][_swipeIndex];
    }

    function getMerchantTotalSwipePercentage(uint256 _merchantId) external view returns (uint256) {
        return idToMerchant[_merchantId].totalSwipePercentage;
    }

    function calculateCreditLimit(uint256 _merchantId) internal view returns (uint256) {
        Merchant storage merchant = idToMerchant[_merchantId];
        return merchant.verifiedWeeklyRevenue * merchant.maxSpecifiedPercentage * 52 / merchant.factorForNewSwipes;
    }

    function calculateSwipePercentage(
        uint256 _amount,
        uint256 _factorRate,
        uint256 _verifiedWeeklyRevenue
    ) internal pure returns (uint256) {
        return _amount * _factorRate / _verifiedWeeklyRevenue / 52;
    }
}
