// SPDX-License-Identifier: GPL-3.0-or-later
/*

    Copyright 2024 Dolomite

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

import { IRouterBase } from "../routers/interfaces/IRouterBase.sol";


/**
 * @title   IStewardsRainAuthRouter
 * @author  Dolomite
 *
 * @notice  Interface for the Stewards Rain Auth Router handling card transaction authorizations
 *          funded via Dolomite Margin borrows and batched merchant repayments.
 */
interface IStewardsRainAuthRouter is IRouterBase {

    enum AuthStatus {
        NONE,
        DECLINED,
        APPROVED,
        SETTLED
    }

    enum DeclineReason {
        NONE,
        INSUFFICIENT_BALANCE,
        INSUFFICIENT_COLLATERAL,
        ACCOUNT_DISABLED,
        VELOCITY_LIMIT_EXCEEDED
    }

    struct Merchant {
        uint256 verifiedWeeklyRevenue;
        uint256 maxSpecifiedPercentage;
        uint32 factorForNewSwipes;

        uint256 outstandingPrincipal;
        uint256 existingHolds;
        uint32 currentTotalSwipePercentage;
        uint24 swipesCounter;
        bytes32 openSwipesHash;
        
        // mainly for revenue calculation
        uint256 totalRepaidAmount;
        uint256 totalPrincipalRepaid;

        bool enabled;
    }

    struct Swipe {
        uint24 swipeId;
        uint48 amount;
        uint48 principalOutstanding;
        uint48 factorOutstanding;
        uint32 factorRate;
        uint32 swipePercentage;
        bool discountApplied; // if true, the swipe must be closed out in same transaction
    }
    struct WriteOffInfo {
        uint24 swipeIndex;
        uint24 swipeId;
        uint48 principalWriteoff;
        uint48 factorWriteoff; 
    }

    struct RepaymentAuthParams {
        address from;
        uint256 validAfter;
        uint256 validBefore;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    struct MerchantRepaymentInfo {
        uint256 merchantId;
        uint256[] swipes;
        uint256 repayAmount;
        WriteOffInfo[] writeoffs;
    }

    struct AuthRecord {
        AuthStatus status;
        DeclineReason reason;
        uint256 merchantId;
        uint256 amount;
        bytes32 authHash;
        bytes32 paramsHash;
    }

    // ========================================================
    // ======================== Events ========================
    // ========================================================

    event OwnerUpdated(address indexed oldOwner, address indexed newOwner);
    event RelayerUpdated(address indexed relayer, bool isRelayer);
    event RainFloatUpdated(address oldFloat, address newFloat);
    event StewardsVaultUpdated(address vaultOwner, uint256 vaultAccountNumber);

    event MCAOpened(
        uint256 indexed merchantId,
        uint24 swipeId,
        uint48 amount,
        uint32 factorRate,
        uint32 swipePercentage
    );

    event MCAClosed(
        uint256 indexed merchantId,
        uint24 swipeId
    );

    event MCAWriteoff(
        uint24 indexed swipeId,
        uint48 principalWriteoff,
        uint48 factorWriteoff
    );

    event MerchantConfigured(
        uint256 indexed merchantId,
        uint256 verifiedWeeklyRevenue,
        uint256 maxSpecifiedPercentage,
        uint32 factorForNewSwipes,
        bool enabled
    );

    event AuthFunded(
        bytes32 indexed authId,
        uint256 indexed merchantId,
        uint256 amount,
        bytes32 authHash
    );

    event AuthDeclined(
        bytes32 indexed authId,
        uint256 indexed merchantId,
        uint256 amount,
        bytes32 authHash,
        DeclineReason reason
    );

    event AuthAlreadyResolved(
        bytes32 indexed authId,
        uint256 indexed merchantId,
        AuthStatus status,
        DeclineReason reason,
        uint256 amount,
        bytes32 authHash
    );

    event MerchantRepaid(
        uint256 indexed merchantId,
        uint256 repaymentAmount,
        uint256 principalPaid,
        uint256 factorPaid,
        uint256 remainingPrincipal
    );

    event BatchRepaid(
        uint256 indexed batchId,
        bytes32 indexed batchDigest,
        uint256 totalAmount,
        uint256 merchantCount
    );

    // ========================================================
    // ======================== Errors ========================
    // ========================================================

    error NotOwner();
    error NotRelayer();
    error ZeroAddress();
    error InvalidBatchSize();
    error InvalidBatchOrder();
    error BatchAlreadyProcessed(uint256 batchId);
    error InvalidRepaymentAmount();
    error AuthReplayConflict(bytes32 authId);
    error InvalidFactor();
    error ArrayLengthMismatch();

    // ========================================================
    // ==================== Admin Functions ===================
    // ========================================================

    // function ownerSetVerifiedWeeklyRevenue(
    //     uint256 _merchantId,
    //     uint256 _verifiedWeeklyRevenue
    // ) external;

    // function ownerSetFactorRate(
    //     uint256 _merchantId,
    //     uint256 _factorRate
    // ) external;

    // function ownerSetMaxSpecifiedPercentage(
    //     uint256 _merchantId,
    //     uint256 _maxSpecifiedPercentage
    // ) external;

    // // ========================================================
    // // ================== External Functions ==================
    // // ========================================================

    // function initialize(
    //     address _relayer,
    //     address _rainFloat,
    //     address _stewardsVaultOwner,
    //     uint256 _stewardsVaultAccountNumber
    // ) external;

    // // checks if current credit limit - holds > amount
    // // places a hold on the funds for the merchant account
    // function fundAuth(
    //     bytes32 _authId,
    //     uint256 _merchantId,
    //     uint256 _amount,
    //     bytes32 _authHash
    // ) external returns (AuthStatus status, DeclineReason reason);

    // // reduces the hold from the authId and creates a swipe for the final settle amount
    // // if it's a force payment that had no hold, we just create a swipe
    // function settlePayment(
    //     bytes32 _authId,
    //     uint256 _merchantId,
    //     uint256 _settleAmount
    // ) external;

    // function repay(
    //     MerchantRepaymentInfo[] memory _repayments
    // ) external;

    // function repayBatch(
    //     uint256 _batchId,
    //     MerchantRepaymentInfo[] memory _repayments
    // ) external;

    // // ========================================================
    // // ==================== View Functions ====================
    // // ========================================================

    // function calculateBatchDigest(
    //     uint256 _batchId,
    //     uint256[] calldata _merchantIds,
    //     uint256[] calldata _amounts
    // ) external view returns (bytes32);

    // function getAuthRecord(bytes32 _authId) external view returns (AuthRecord memory);

    // function isRelayer(address _relayer) external view returns (bool);

    // function isBatchProcessed(uint256 _batchId) external view returns (bool);

    // function rainFloat() external view returns (address);

    // function stewardsVaultOwner() external view returns (address);

    // function stewardsVaultAccountNumber() external view returns (uint256);
}
