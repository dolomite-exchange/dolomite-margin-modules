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

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Require } from "../protocol/lib/Require.sol";

import "hardhat/console.sol";

contract StewardsLedgerViewFunction {

    // ========================================================
    // ====================== Constants =======================
    // ========================================================

    bytes32 private constant _FILE = "StewardsLedgerMemoryTest";

    uint32 public constant BASE = 10_000_000;

    uint256 private constant INDEX_OFFSET = 0;
    uint256 private constant AMOUNT_OFFSET = 24;
    uint256 private constant PRINCIPAL_OFFSET = 88;
    uint256 private constant FACTOR_RATE_OFFSET = 152;
    uint256 private constant SWIPE_PERCENTAGE_OFFSET = 184;

    uint256 private constant UINT64_MASK = type(uint64).max;
    uint256 private constant UINT32_MASK = type(uint32).max;

    struct Merchant {
        uint256 verifiedWeeklyRevenue;
        uint256 maxSpecifiedPercentage;
        uint32 factorForNewSwipes;

        uint256 outstandingPrincipal;
        uint256 currentTotalSwipePercentage;
        uint256 swipesCounter;
        bytes32 openSwipesHash;

        // mainly for revenue calculation
        uint256 totalRepaidAmount;
        uint256 totalPrincipalRepaid;

        bool enabled;
    }

    struct Swipe {
        uint24 index;
        uint64 amount;
        uint64 principalOutstanding;
        uint32 factorRate;
        uint32 swipePercentage;
    }

    uint256 merchantCounter;
    mapping(uint256 => Merchant) idToMerchant;

    // ========================================================
    // ===================== Admin Functions ==================
    // ========================================================

    function ownerAddMerchant(
        uint256 _verifiedWeeklyRevenue,
        uint256 _maxSpecifiedPercentage,
        uint32 _factorForNewSwipes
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
        // require that merchantId is active
        Merchant storage merchant = idToMerchant[_merchantId];
        merchant.verifiedWeeklyRevenue = _verifiedWeeklyRevenue;
        // emit event
    }

    // ========================================================
    // ================== External Functions ==================
    // ========================================================

    function authorizeSwipe(uint256 _merchantId, uint64 _amount) external {
        // @todo needs to check holds and switch this to settlement
        // @todo verify msg.sender is rain
        Merchant storage merchant = idToMerchant[_merchantId];

        Require.that(
            merchant.outstandingPrincipal + _amount <= calculateCreditLimit(_merchantId),
            _FILE,
            "Insufficient credit limit"
        );
        Require.that(merchant.swipesCounter <= type(uint24).max, _FILE, "Swipe index overflow");

        uint256 newSwipePercentage = calculateSwipePercentage(_amount, merchant.factorForNewSwipes, merchant.verifiedWeeklyRevenue);

        // update merchant
        // @todo safe casts
        merchant.outstandingPrincipal += _amount;
        merchant.openSwipesHash = _hashSwipe(
            merchant.openSwipesHash,
            _packSwipe(
                uint24(merchant.swipesCounter),
                _amount,
                _amount,
                merchant.factorForNewSwipes,
                uint32(newSwipePercentage)
            )
        );
        merchant.swipesCounter++;
        merchant.currentTotalSwipePercentage += newSwipePercentage;
    }

    function repay(
        uint256 _merchantId,
        uint256[] memory _openSwipes,
        uint256 _repayAmount
    ) external returns (uint256[] memory) {
        // @todo add msg.sender validation
        Merchant storage merchant = idToMerchant[_merchantId];
        uint256 verifiedWeeklyRevenue = merchant.verifiedWeeklyRevenue;

        uint256 totalPrincipalRepaid;
        uint256 totalFactorRepaid;
        bytes32 calculatedHash;

        // do standard repayments
        for (uint256 i; i < _openSwipes.length;) {
            uint256 packed = _openSwipes[i];
            calculatedHash = _hashSwipe(calculatedHash, packed);

            if (_repayAmount != 0) {
                uint256 principalOutstanding = _getPrincipalOutstanding(packed);
                uint256 factorRate = _getFactorRate(packed);

                uint256 expectedPaymentAmount = verifiedWeeklyRevenue * _getSwipePercentage(packed) / BASE;
                uint256 paymentAmount = _repayAmount < expectedPaymentAmount ? _repayAmount : expectedPaymentAmount;

                uint256 principalRepaid = paymentAmount * BASE / factorRate;
                if (principalRepaid > principalOutstanding) {
                    // @audit check rounding issues
                    principalRepaid = principalOutstanding;
                    paymentAmount = principalOutstanding * factorRate / BASE;
                }

                totalPrincipalRepaid += principalRepaid;
                totalFactorRepaid += paymentAmount - principalRepaid;

                _repayAmount -= paymentAmount;

                _openSwipes[i] = _setPrincipalOutstanding(packed, uint64(principalOutstanding - principalRepaid));
            }

            unchecked {
                ++i;
            }
        }

        // do overpayments
        // @audit ask about overpayments. Do they ever make a deal? Or is it always by factor rate percentage
        for (uint256 i; i < _openSwipes.length && _repayAmount != 0;) {
            uint256 packed = _openSwipes[i];
            uint256 principalOutstanding = _getPrincipalOutstanding(packed);

            if (principalOutstanding != 0) {
                uint256 factorRate = _getFactorRate(packed);
                uint256 paymentToClose = principalOutstanding * factorRate / BASE;

                uint256 paymentAmount;
                uint256 principalRepaid;

                if (_repayAmount >= paymentToClose) {
                    paymentAmount = paymentToClose;
                    principalRepaid = principalOutstanding;
                } else {
                    paymentAmount = _repayAmount;
                    principalRepaid = paymentAmount * BASE / factorRate;
                }

                totalPrincipalRepaid += principalRepaid;
                totalFactorRepaid += paymentAmount - principalRepaid;
                _repayAmount -= paymentAmount;

                _openSwipes[i] = _setPrincipalOutstanding(packed, uint64(principalOutstanding - principalRepaid));
            }

            unchecked {
                ++i;
            }
        }

        Require.that(
            merchant.openSwipesHash == calculatedHash,
            _FILE,
            "Invalid open swipes"
        );
        merchant.openSwipesHash = _calculateHash(_openSwipes);
        // emit repayment event

        return _openSwipes;
    }

    function _getIndex(
        uint256 _packed
    ) internal pure returns (uint24) {
        return uint24(_packed >> INDEX_OFFSET);
    }

    function _getAmount(
        uint256 _packed
    ) internal pure returns (uint64) {
        return uint64(_packed >> AMOUNT_OFFSET);
    }

    function _getPrincipalOutstanding(
        uint256 _packed
    ) internal pure returns (uint64) {
        return uint64(_packed >> PRINCIPAL_OFFSET);
    }

    function _getFactorRate(
        uint256 _packed
    ) internal pure returns (uint32) {
        return uint32(_packed >> FACTOR_RATE_OFFSET);
    }

    function _getSwipePercentage(
        uint256 _packed
    ) internal pure returns (uint32) {
        return uint32(_packed >> SWIPE_PERCENTAGE_OFFSET);
    }

    function _setPrincipalOutstanding(
        uint256 _packed,
        uint64 _principalOutstanding
    ) internal pure returns (uint256) {
        return (_packed & ~(UINT64_MASK << PRINCIPAL_OFFSET)) | (uint256(_principalOutstanding) << PRINCIPAL_OFFSET);
    }

    function _hashSwipe(bytes32 _previousHash, uint256 _packedSwipe) internal pure returns (bytes32 result) {
        // Both words fit in the 64-byte scratch space, so no new memory is allocated.
        assembly {
            mstore(0x00, _previousHash)
            mstore(0x20, _packedSwipe)
            result := keccak256(0x00, 0x40)
        }
    }

    function _calculateHash(uint256[] memory _swipes) internal pure returns (bytes32 newHash) {
        uint256 length = _swipes.length;

        for (uint256 i; i < length;) {
            uint256 packed = _swipes[i];

            if (_getPrincipalOutstanding(packed) == 0) {
                // emit swipe closed
            } else {
                newHash = _hashSwipe(newHash, packed);
            }

            unchecked {
                ++i;
            }
        }
    }

    function _packSwipe(
        uint24 _index,
        uint64 _amount,
        uint64 _principalOutstanding,
        uint32 _factorRate,
        uint32 _swipePercentage
    ) internal pure returns (uint256) {
        return (uint256(_index) << INDEX_OFFSET)
            | (uint256(_amount) << AMOUNT_OFFSET)
            | (uint256(_principalOutstanding) << PRINCIPAL_OFFSET)
            | (uint256(_factorRate) << FACTOR_RATE_OFFSET)
            | (uint256(_swipePercentage) << SWIPE_PERCENTAGE_OFFSET);
    }

    // ========================================================
    // ===================== View Functions ===================
    // ========================================================

    function getMerchantTotalSwipePercentage(uint256 _merchantId) external view returns (uint256) {
        return idToMerchant[_merchantId].currentTotalSwipePercentage;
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
