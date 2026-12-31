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

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { SafeCast } from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import { PackedSwipes } from "./PackedSwipes.sol";
import { Require } from "../protocol/lib/Require.sol";

import { IStewardsLedger } from "./interfaces/IStewardsLedger.sol";


/**
 * @title   StewardsLedger
 * @author  Dolomite
 *
 * @notice  Abstract contract for storing MCA's onto a ledger
 */
abstract contract StewardsLedger is IStewardsLedger {
    using PackedSwipes for uint256;
    using Math for uint256;

    // ========================================================
    // ====================== Constants =======================
    // ========================================================

    bytes32 private constant _FILE = "StewardsLedger";
    uint48 public constant ONE_FACTOR_BPS = 1_000_000_000_000;

    // ========================================================
    // ======================= Storage ========================
    // ========================================================

    mapping(uint256 => Merchant) private merchants;

    // ========================================================
    // ================= Internal Functions ===================
    // ========================================================

    function _configureMerchant(
        uint256 _merchantId,
        uint256 _verifiedWeeklyRevenue,
        uint256 _maxSpecifiedPercentage,
        uint48 _factorForNewSwipes,
        bool _enabled
    ) internal {
        Merchant storage merchant = merchants[_merchantId];

        Require.that(
            _factorForNewSwipes > ONE_FACTOR_BPS,
            _FILE,
            "Invalid factor"
        );
        Require.that(
            _maxSpecifiedPercentage < ONE_FACTOR_BPS,
            _FILE,
            "Invalid max percentage"
        );

        merchant.verifiedWeeklyRevenue = _verifiedWeeklyRevenue;
        merchant.maxSpecifiedPercentage = _maxSpecifiedPercentage;
        merchant.factorForNewSwipes = _factorForNewSwipes;
        merchant.enabled = _enabled;

        emit MerchantConfigured(_merchantId, _verifiedWeeklyRevenue, _maxSpecifiedPercentage, _factorForNewSwipes, _enabled);
    }

    function _placeHold(uint256 _merchantId, bytes32 _authId, uint64 _holdAmount) internal {
        merchants[_merchantId].existingHolds += _holdAmount;
        emit HoldPlaced(_merchantId, _authId, _holdAmount);
    }

    function _releaseHold(uint256 _merchantId, bytes32 _authId, uint64 _holdAmount) internal {
        merchants[_merchantId].existingHolds -= _holdAmount;
        emit HoldReleased(_merchantId, _authId, _holdAmount);
    }

    function _openMCA(uint256 _merchantId, uint64 _amount) internal {
        Merchant storage merchant = merchants[_merchantId];

        uint48 factorRate = merchant.factorForNewSwipes;
        Require.that(
            _amount != 0,
            _FILE,
            "Invalid MCA amount"
        );

        uint24 swipeId = merchant.swipesCounter++;
        uint48 swipePercentage = SafeCast.toUint48(
            _calculateSwipePercentage(_amount, factorRate, merchant.verifiedWeeklyRevenue)
        );

        merchant.outstandingPrincipal += _amount;
        merchant.currentTotalSwipePercentage += swipePercentage;
        merchant.openSwipesHash = _hashSwipe(
            merchant.openSwipesHash,
            PackedSwipes.packSwipe(swipeId, _amount, _amount, factorRate, swipePercentage)
        );

        emit MCAOpened(_merchantId, swipeId, _amount, factorRate, swipePercentage);
    }

    function _executeMerchantRepayment(
        MerchantRepaymentInfo memory _info
    ) internal returns (uint256[] memory) {
        Merchant storage merchant = merchants[_info.merchantId];
        uint256 verifiedWeeklyRevenue = merchant.verifiedWeeklyRevenue;

        uint256 remainingRepaymentAmount = _info.repayAmount;
        uint256 totalPrincipalRepaid;
        uint256 totalFactorRepaid;
        bytes32 calculatedHash;

        // do standard repayments
        for (uint256 i; i < _info.swipes.length; ++i) {
            uint256 packed = _info.swipes[i];
            calculatedHash = _hashSwipe(calculatedHash, packed);

            if (remainingRepaymentAmount != 0) {
                (uint256 principalPaid, uint256 factorPaid) = _calculateRepayment(packed, verifiedWeeklyRevenue, remainingRepaymentAmount);

                _info.swipes[i] = packed.decreasePrincipalOutstanding(principalPaid);

                totalPrincipalRepaid += principalPaid;
                totalFactorRepaid += factorPaid;
                remainingRepaymentAmount -= (principalPaid + factorPaid);
            }
        }

        Require.that(
            merchant.openSwipesHash == calculatedHash,
            _FILE,
            "Invalid open swipes"
        );

        // do overpayments
        for (uint256 i; i < _info.swipes.length && remainingRepaymentAmount != 0; ++i) {
            uint256 packed = _info.swipes[i];
            (uint256 principalPaid, uint256 factorPaid) = _calculateOverpayment(packed, remainingRepaymentAmount);

            _info.swipes[i] = packed.decreasePrincipalOutstanding(principalPaid);

            totalPrincipalRepaid += principalPaid;
            totalFactorRepaid += factorPaid;
            remainingRepaymentAmount -= (principalPaid + factorPaid);
        }

        // update merchant
        merchant.outstandingPrincipal -= uint64(totalPrincipalRepaid); // @todo safecast
        merchant.totalRepaidAmount += _info.repayAmount;
        merchant.totalPrincipalRepaid += totalPrincipalRepaid;

        Require.that(
            _info.repayAmount == totalPrincipalRepaid + totalFactorRepaid,
            _FILE,
            "Invalid repayAmount"
        );

        if (_info.isClosureWithWriteoff) {
            // @dev This is mainly just so we emit the closed events for any MCA that was fully repaid
            _finalizeSwipes(_info.merchantId, _info.swipes, merchant.currentTotalSwipePercentage);

            // @follow-up what parameters do we want here. Maybe merchant closed with writeoff?
            emit MCAWriteoff(_info.merchantId, merchant.outstandingPrincipal);
            merchant.openSwipesHash = bytes32(0);
            merchant.currentTotalSwipePercentage = 0;
            merchant.outstandingPrincipal = 0;

        } else {
            (merchant.openSwipesHash, merchant.currentTotalSwipePercentage) = _finalizeSwipes(_info.merchantId, _info.swipes, merchant.currentTotalSwipePercentage);

            emit MerchantRepaid(_info.merchantId, _info.repayAmount, totalPrincipalRepaid, totalFactorRepaid, merchant.outstandingPrincipal);
        }

        // @follow-up Do we want to return the new swipe arrays? Probably makes offchain easier but does add a good bit of gas.
        return _info.swipes;
    }

    function _finalizeSwipes(
        uint256 _merchantId,
        uint256[] memory _swipes,
        uint48 _currentSwipeTotal
    ) internal returns (bytes32 newHash, uint48 newTotalSwipePercentage) {
        for (uint256 i; i < _swipes.length; ++i) {
            uint256 packed = _swipes[i];

            if (packed.getPrincipalOutstanding() == 0) {
                emit MCAClosed(_merchantId, packed.getSwipeId());
                _currentSwipeTotal -= packed.getSwipePercentage();
                continue;
            }

            newHash = _hashSwipe(newHash, packed);
        }

        return (newHash, _currentSwipeTotal);
    }

    // ========================================================
    // ==================== View Functions ====================
    // ========================================================

    function getMerchant(uint256 _merchantId) external view returns (Merchant memory) {
        return merchants[_merchantId];
    }

    function getMerchantTotalRepaidAmount(uint256 _merchantId) external view returns (uint256) {
        return merchants[_merchantId].totalRepaidAmount;
    }

    function getMerchantTotalPrincipalRepaid(uint256 _merchantId) external view returns (uint256) {
        return merchants[_merchantId].totalPrincipalRepaid;
    }

    /// @notice Returns the expected weekly repayment in cents, capped by the merchant's maximum specified percentage.
    function getExpectedRepaymentAmount(uint256 _merchantId) external view returns (uint256) {
        Merchant storage merchant = merchants[_merchantId];
        uint256 percentage = merchant.currentTotalSwipePercentage < merchant.maxSpecifiedPercentage
            ? merchant.currentTotalSwipePercentage
            : merchant.maxSpecifiedPercentage;

        return merchant.verifiedWeeklyRevenue * percentage / ONE_FACTOR_BPS;
    }

    function calculateCreditLimit(
        uint256 _merchantId
    ) public view returns (uint256) {
        Merchant storage merchant = merchants[_merchantId];

        return merchant.verifiedWeeklyRevenue * merchant.maxSpecifiedPercentage * 52 / merchant.factorForNewSwipes;
    }

    function calculateAvailableSpend(
        uint256 _merchantId
    ) public view returns (uint256) {
        Merchant storage merchant = merchants[_merchantId];

        uint256 creditLimit = calculateCreditLimit(_merchantId);
        uint256 spent = uint256(merchant.outstandingPrincipal) + merchant.existingHolds;

        if (spent >= creditLimit) {
            return 0;
        } else {
            return creditLimit - spent;
        }
    }

    function isMerchantEnabled(uint256 _merchantId) public view returns (bool) {
        return merchants[_merchantId].enabled;
    }

    // ========================================================
    // ================== Internal Functions ==================
    // ========================================================

    function _hashSwipe(bytes32 _previousHash, uint256 _packedSwipe) internal pure returns (bytes32 result) {
        // Both words fit in the 64-byte scratch space, so no new memory is allocated.
        assembly {
            mstore(0x00, _previousHash)
            mstore(0x20, _packedSwipe)
            result := keccak256(0x00, 0x40)
        }
    }

    function _calculateRepayment(
        uint256 _packed,
        uint256 _verifiedWeeklyRevenue,
        uint256 _repayAmount
    ) internal pure returns (uint256 principalRepaid, uint256 factorRepaid) {
        uint256 principalOutstanding = _packed.getPrincipalOutstanding();
        uint256 factorRate = _packed.getFactorRate();

        uint256 expectedPaymentAmount = _verifiedWeeklyRevenue.mulDiv(_packed.getSwipePercentage(), ONE_FACTOR_BPS);
        uint256 paymentAmount = _repayAmount < expectedPaymentAmount ? _repayAmount : expectedPaymentAmount;

        principalRepaid = paymentAmount.mulDiv(ONE_FACTOR_BPS, factorRate, Math.Rounding.Up);
        if (principalRepaid > principalOutstanding) {
            principalRepaid = principalOutstanding;
            paymentAmount = principalOutstanding.mulDiv(factorRate, ONE_FACTOR_BPS);
        }

        factorRepaid = paymentAmount - principalRepaid;

        return (principalRepaid, factorRepaid);
    }

    function _calculateOverpayment(
        uint256 _packed,
        uint256 _repayAmount
    ) internal pure returns (uint256 principalRepaid, uint256 factorRepaid) {
        uint256 principalOutstanding = _packed.getPrincipalOutstanding();
        uint256 factorRate = _packed.getFactorRate();
        uint256 paymentToClose = principalOutstanding * factorRate / ONE_FACTOR_BPS;

        if (_repayAmount >= paymentToClose) {
            return (principalOutstanding, paymentToClose - principalOutstanding);
        }

        principalRepaid = _repayAmount.mulDiv(ONE_FACTOR_BPS, factorRate, Math.Rounding.Up);
        return (principalRepaid, _repayAmount - principalRepaid);
    }


    function _calculateSwipePercentage(
        uint256 _amount,
        uint256 _factorRate,
        uint256 _verifiedWeeklyRevenue
    ) internal pure returns (uint256) {
        // @audit do we want to enforce this is at least 1
        return _amount * _factorRate / (_verifiedWeeklyRevenue * 52);
    }
}
