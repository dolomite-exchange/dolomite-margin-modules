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

    uint256 private constant _PRINCIPAL_MASK = uint256(type(uint64).max) << 88;
    uint256 private constant _CLOSED_MASK = uint256(1) << 216;

    struct Merchant {
        uint256 verifiedWeeklyRevenue;
        uint256 maxSpecifiedPercentage;
        uint256 factorForNewSwipes;

        uint256 outstandingPrincipal;
        uint256 totalRepaidAmount;
        uint256 totalSwipePercentage;

        uint256 numOpenSwipes;
        bytes32 openSwipesHash;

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
        // require that merchantId is active
        Merchant storage merchant = idToMerchant[_merchantId];
        merchant.verifiedWeeklyRevenue = _verifiedWeeklyRevenue;
        // emit event
    }

    // ========================================================
    // ================== External Functions ==================
    // ========================================================

    // @audit Amounts need to handle decimals
    function authorizeSwipe(uint256 _merchantId, uint256 _amount) external {
        // @todo needs to check holds and switch this to settlement
        Merchant storage merchant = idToMerchant[_merchantId];

        // check outstanding principal + amount < credit limit
        Require.that(
            merchant.outstandingPrincipal + _amount <= calculateCreditLimit(_merchantId),
            _FILE,
            "Insufficient credit limit"
        );
        merchant.outstandingPrincipal += _amount;

        // store swipe
        uint256 newSwipePercentage = calculateSwipePercentage(_amount, merchant.factorForNewSwipes, merchant.verifiedWeeklyRevenue);

        // @todo safe casts
        Swipe storage swipe = merchantToSwipes[_merchantId].push();
        swipe.index = uint24(merchantToSwipes[_merchantId].length - 1);
        swipe.amount = uint64(_amount);
        swipe.principalOutstanding = uint64(_amount);
        swipe.factorRate = uint32(merchant.factorForNewSwipes);
        swipe.swipePercentage = uint32(newSwipePercentage);

        // update merchant hash
        merchant.openSwipesHash = _hashSwipe(merchant.openSwipesHash, _packSwipe(swipe));
        merchant.totalSwipePercentage += newSwipePercentage;
        merchant.numOpenSwipes++;
    }

    // @todo maybe figure out a way to do this with a cursor and multiple function calls
    function repay(
        uint256 _merchantId,
        uint256[] memory _openSwipes,
        uint256 _repayAmount
    ) external returns (uint256[] memory) {
        Merchant storage merchant = idToMerchant[_merchantId];
        uint256 verifiedWeeklyRevenue = merchant.verifiedWeeklyRevenue;

        uint256 totalPrincipalRepaid;
        uint256 totalFactorRepaid;
        bytes32 calculatedHash;

        // do standard repayments
        for (uint256 i; i < _openSwipes.length;) {
            uint256 packed = _openSwipes[i];
            // Open swipes have a zero closed flag and zero unused upper bits.
            Require.that(packed >> 216 == 0, _FILE, "Invalid open swipes");
            calculatedHash = _hashSwipe(calculatedHash, packed);

            // Continue hashing the entire input after the payment is exhausted.
            if (_repayAmount == 0) {
                unchecked {
                    ++i;
                }
                continue;
            }

            uint256 principalOutstanding = uint64(packed >> 88);
            uint256 factorRate = uint32(packed >> 152);
            uint256 expectedPaymentAmount = verifiedWeeklyRevenue * uint32(packed >> 184) / BASE;
            uint256 principalPortion = expectedPaymentAmount * BASE / factorRate;

            if (_repayAmount >= expectedPaymentAmount && principalOutstanding >= principalPortion) {
                // expected payment amount and leftover outstanding principal
                principalOutstanding -= principalPortion;
                totalPrincipalRepaid += principalPortion;
                totalFactorRepaid += expectedPaymentAmount - principalPortion;

                _repayAmount -= expectedPaymentAmount;
            } else if (_repayAmount >= expectedPaymentAmount && principalOutstanding < principalPortion) {
                // expected payment amount with leftovers
                uint256 paymentAmount = principalOutstanding * factorRate / BASE;

                _repayAmount -= paymentAmount;
                totalPrincipalRepaid += principalOutstanding;
                totalFactorRepaid += paymentAmount - principalOutstanding;
                principalOutstanding = 0;
            } else {
                // repayAmount left is less than the expectedPaymentAmount. This is an underpayment
                assert(_repayAmount < expectedPaymentAmount);

                uint256 principalAmount = _repayAmount * BASE / factorRate;
                if (principalAmount >= principalOutstanding) {
                    uint256 paymentAmount = principalOutstanding * factorRate / BASE;

                    _repayAmount -= paymentAmount;
                    totalPrincipalRepaid += principalOutstanding;
                    totalFactorRepaid += paymentAmount - principalOutstanding;
                    principalOutstanding = 0;
                } else {
                    totalPrincipalRepaid += principalAmount;
                    totalFactorRepaid += _repayAmount - principalAmount;
                    _repayAmount = 0;
                    principalOutstanding -= principalAmount;
                }
            }

            _openSwipes[i] = _updatePrincipal(packed, uint64(principalOutstanding));
            unchecked {
                ++i;
            }
        }

        // do overpayments
        // @audit ask about overpayments. Do they ever make a deal? Or is it always by factor rate percentage
        uint256 cursor;
        while (_repayAmount > 0) {
            uint256 packed = _openSwipes[cursor];
            uint256 principalOutstanding = uint64(packed >> 88);
            uint256 factorRate = uint32(packed >> 152);
            uint256 paymentToClose = principalOutstanding * factorRate / BASE;

            if (_repayAmount >= paymentToClose) {
                totalPrincipalRepaid += principalOutstanding;

                principalOutstanding = 0;

                _repayAmount -= paymentToClose;
            } else {
                uint256 principalAmount = _repayAmount * BASE / factorRate;
                totalPrincipalRepaid += principalAmount;
                principalOutstanding -= principalAmount;
                _repayAmount = 0;
            }

            _openSwipes[cursor] = _updatePrincipal(packed, uint64(principalOutstanding));
            cursor++;
        }

        Require.that(
            merchant.openSwipesHash == calculatedHash,
            _FILE,
            "Invalid open swipes"
        );
        merchant.openSwipesHash = _calculateHash(_openSwipes);

        return _openSwipes;
    }

    function _updatePrincipal(uint256 _packed, uint64 _newPrincipal) internal pure returns (uint256) {
        return (_packed & ~(_PRINCIPAL_MASK | _CLOSED_MASK))
            | (uint256(_newPrincipal) << 88)
            | (_newPrincipal == 0 ? _CLOSED_MASK : 0);
    }

    function _packSwipe(Swipe memory _swipe) internal pure returns (uint256) {
        // Offsets follow the current uint24 / uint64 / uint64 / uint32 / uint32 / bool layout.
        return uint256(_swipe.index)
            | (uint256(_swipe.amount) << 24)
            | (uint256(_swipe.principalOutstanding) << 88)
            | (uint256(_swipe.factorRate) << 152)
            | (uint256(_swipe.swipePercentage) << 184)
            | (uint256(_swipe.isClosed ? 1 : 0) << 216);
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
        for (uint256 i; i < _swipes.length;) {
            uint256 packed = _swipes[i];
            if ((packed & _CLOSED_MASK) == 0) {
                newHash = _hashSwipe(newHash, packed);
            }
            unchecked {
                ++i;
            }
        }
    }

    // ========================================================
    // ===================== View Functions ===================
    // ========================================================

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
