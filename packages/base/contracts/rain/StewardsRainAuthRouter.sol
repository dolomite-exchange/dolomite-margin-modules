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
import { RouterBase } from "../routers/RouterBase.sol";
import { IStewardsRainAuthRouter } from "./IStewardsRainAuthRouter.sol";
import { IERC20WithAuthorization } from "../interfaces/IERC20WithAuthorization.sol";
import { AccountActionLib } from "../lib/AccountActionLib.sol";
import { AccountBalanceLib } from "../lib/AccountBalanceLib.sol";
import { IDolomiteStructs } from "../protocol/interfaces/IDolomiteStructs.sol";
import { PackedSwipes } from "./PackedSwipes.sol";


/**
 * @title   StewardsRainAuthRouter
 * @author  Dolomite
 *
 * @notice  Router for handling Rain card authorization flows funded by borrowing USD stablecoin
 *          from a shared Stewards collateral vault on Dolomite Margin, with support for batched
 *          merchant repayments authorized via EIP-3009.
 */
contract StewardsRainAuthRouter is RouterBase, IStewardsRainAuthRouter {
    using SafeERC20 for IERC20;
    using PackedSwipes for uint256;

    // ========================================================
    // ====================== Constants =======================
    // ========================================================

    bytes32 private constant _FILE = "StewardsRainAuthRouter";

    bytes32 public constant SETTLEMENT_TYPE_IDENTIFIER = keccak256("Stewards.MerchantBatchRepayment.v1");
    uint256 public constant MAX_BATCH_SIZE = 128;
    uint256 public constant CENTS_TO_USDC = 10_000;

    uint256 public immutable USDC_MARKET_ID;

    // ========================================================
    // ======================= Storage ========================
    // ========================================================

    address public rainFloat;
    address public stewardsVaultOwner;
    uint256 public stewardsVaultAccountNumber;

    mapping(address => bool) public isRelayer;
    mapping(uint256 => bool) public isBatchProcessed;
    mapping(bytes32 => AuthRecord) public authRecords;

    // ========================================================
    // ===================== Modifiers ========================
    // ========================================================

    modifier onlyRelayer(address _caller) {
        if (!isRelayer[_caller]) revert NotRelayer();
        _;
    }

    // ========================================================
    // ===================== Constructor ======================
    // ========================================================

    constructor(
        uint256 _usdcMarketId,
        address _dolomiteRegistry,
        address _dolomiteMargin
    ) RouterBase(_dolomiteRegistry, _dolomiteMargin) {
        USDC_MARKET_ID = _usdcMarketId;
    }

    // ========================================================
    // ====================== Initializer =====================
    // ========================================================

    function initialize(
        address _relayer,
        address _rainFloat,
        address _stewardsVaultOwner,
        uint256 _stewardsVaultAccountNumber
    ) external initializer {
        __ReentrancyGuardUpgradeable__init();

        _ownerSetRelayer(_relayer, true);
        _ownerSetRainFloat(_rainFloat);
        _ownerSetStewardsVault(_stewardsVaultOwner, _stewardsVaultAccountNumber);
    }

    // ========================================================
    // ================== External Functions ==================
    // ========================================================

    /// @notice Authorizes and funds an Rain card transaction by borrowing USDC from Dolomite Margin.
    /// @param _authId Unique Rain/card auth id.
    /// @param _merchantId Merchant identifier.
    /// @param _amount Auth amount in cents.
    /// @param _authHash Hash of the Rain auth payload / payment context.
    function fundAuth(
        bytes32 _authId,
        uint256 _merchantId,
        uint48 _amount,
        bytes32 _authHash
    ) external nonReentrant onlyRelayer(msg.sender) returns (AuthStatus status, DeclineReason reason) {
        bytes32 paramsHash = keccak256(abi.encode(_merchantId, _amount, _authHash));
        AuthRecord storage auth = authRecords[_authId];
        Merchant storage merchant = merchants[_merchantId];

        if (auth.status != AuthStatus.NONE) {
            Require.that(
                auth.paramsHash == paramsHash,
                _FILE,
                "Auth Replay Conflict",
                _authId
            );

            emit AuthAlreadyResolved(
                _authId,
                auth.merchantId,
                auth.status,
                auth.reason,
                auth.amount,
                auth.authHash
            );

            // @audit This would return approved again if the same auth id was passed through
            return (auth.status, auth.reason);
        }

        if (!merchant.enabled) {
            return _declineAuth(_authId, _merchantId, _amount, _authHash, paramsHash, DeclineReason.ACCOUNT_DISABLED);
        }

        if (_amount > calculateAvailableSpend(_merchantId)) {
            return _declineAuth(_authId, _merchantId, _amount, _authHash, paramsHash, DeclineReason.INSUFFICIENT_BALANCE);
        }

        _placeHold(_merchantId, _amount);
        authRecords[_authId] = AuthRecord({
            status: AuthStatus.APPROVED,
            reason: DeclineReason.NONE,
            merchantId: _merchantId,
            amount: _amount,
            authHash: _authHash,
            paramsHash: paramsHash
        });

        emit AuthFunded(_authId, _merchantId, _amount, _authHash);
        return (AuthStatus.APPROVED, DeclineReason.NONE);
    }

    /// @notice Authorizes and funds an Rain card transaction by borrowing USDC from Dolomite Margin.
    /// @param _authId Unique Rain/card auth id.
    /// @param _merchantId Merchant identifier.
    /// @param _settlementAmount Final amount of the transaction in cents.
    /// @param _authHash Hash of the Rain auth payload / payment context.
    function settleTransaction(
        bytes32 _authId,
        uint256 _merchantId,
        uint48 _settlementAmount,
        bytes32 _authHash
    ) external nonReentrant onlyRelayer(msg.sender) {
        AuthRecord storage auth = authRecords[_authId];
        Merchant storage merchant = merchants[_merchantId];
        
        bytes32 paramsHash = keccak256(abi.encode(_merchantId, _settlementAmount, _authHash));

        // @todo maybe check authId here to see if it is forced settlement
        if (auth.status == AuthStatus.NONE) {
            // if auth is NONE, it is a forced swipe that didn't have an auth
        } else if (auth.status == AuthStatus.APPROVED) {
            merchant.existingHolds -= auth.amount;
            auth.status = AuthStatus.SETTLED;
        } else {
            assert(auth.status == AuthStatus.SETTLED);
            revert("Auth is already settled");
        }

        if (merchant.factorForNewSwipes < ONE_FACTOR_BPS) revert InvalidFactor();
        _openMCA();
        uint32 swipePercentage = uint32(_calculateSwipePercentage(_settlementAmount, merchant.factorForNewSwipes, merchant.verifiedWeeklyRevenue));
        merchant.outstandingPrincipal += _settlementAmount;
        merchant.openSwipesHash = _hashSwipe(
            merchant.openSwipesHash,
            PackedSwipes.packSwipe(
                merchant.swipesCounter++,
                uint48(_settlementAmount),
                uint48(_settlementAmount),
                merchant.factorForNewSwipes,
                swipePercentage
            )
        );
        merchant.currentTotalSwipePercentage += swipePercentage;

        emit MCAOpened(_merchantId, merchant.swipesCounter, _settlementAmount, merchant.factorForNewSwipes, swipePercentage);

        // @todo check where we will send the funds
        IDolomiteStructs.AssetAmount memory assetAmount = IDolomiteStructs.AssetAmount({
            sign: false,
            denomination: IDolomiteStructs.AssetDenomination.Wei,
            ref: IDolomiteStructs.AssetReference.Delta,
            value: uint256(_settlementAmount) * CENTS_TO_USDC
        });
        AccountActionLib.withdraw(
            DOLOMITE_MARGIN(),
            stewardsVaultOwner,
            stewardsVaultAccountNumber,
            rainFloat,
            USDC_MARKET_ID,
            assetAmount,
            AccountBalanceLib.BalanceCheckFlag.None
        );
    }

    // @follow-up Do we want some kind of check to make sure only 1 repayment happens a week for a merchant
    function repay(
        MerchantRepaymentInfo memory _info,
        RepaymentAuthParams memory _authParams
    ) external returns (uint256[] memory) {
        // @todo add msg.sender validation
        address usdcToken = DOLOMITE_MARGIN().getMarketTokenAddress(USDC_MARKET_ID);
        uint256 repayAmountWei = _info.repayAmount * CENTS_TO_USDC;

        IERC20(usdcToken).safeTransferFrom(_authParams.from, address(this), repayAmountWei);
        IERC20(usdcToken).safeApprove(address(DOLOMITE_MARGIN()), repayAmountWei);
        AccountActionLib.deposit(
            DOLOMITE_MARGIN(),
            stewardsVaultOwner,
            address(this),
            stewardsVaultAccountNumber,
            USDC_MARKET_ID,
            IDolomiteStructs.AssetAmount({
                sign: true,
                denomination: IDolomiteStructs.AssetDenomination.Wei,
                ref: IDolomiteStructs.AssetReference.Delta,
                value: repayAmountWei
            })
        );

        return _executeMerchantRepayment(_info);
    }

    /// @notice Executes batched repayment of merchant card balances using EIP-3009 authorization.
    function repayBatch(
        uint256 _batchId,
        RepaymentAuthParams calldata _authParams,
        MerchantRepaymentInfo[] memory _infos
    ) external nonReentrant {
        uint256 length = _infos.length;

        Require.that(
            length != 0 && length <= MAX_BATCH_SIZE,
            _FILE,
            "Invalid batch length"
        );
        Require.that(
            !isBatchProcessed[_batchId],
            _FILE,
            "Batch already processed"
        );
        Require.that(
            _authParams.from != address(0),
            _FILE,
            "Invalid from address"
        );

        uint256 totalAmount;
        for (uint256 i; i < length; ++i) {
            totalAmount += _infos[i].repayAmount;
            _executeMerchantRepayment(_infos[i]);
        }

        isBatchProcessed[_batchId] = true;

        bytes32 batchDigest = calculateBatchDigest(_batchId, _infos);
        address usdcToken = DOLOMITE_MARGIN().getMarketTokenAddress(USDC_MARKET_ID);

        IERC20WithAuthorization(usdcToken).receiveWithAuthorization(
            _authParams.from,
            address(this),
            totalAmount * CENTS_TO_USDC,
            _authParams.validAfter,
            _authParams.validBefore,
            batchDigest,
            _authParams.v,
            _authParams.r,
            _authParams.s
        );

        IERC20(usdcToken).safeApprove(address(DOLOMITE_MARGIN()), totalAmount * CENTS_TO_USDC);
        AccountActionLib.deposit(
            DOLOMITE_MARGIN(),
            stewardsVaultOwner,
            address(this),
            stewardsVaultAccountNumber,
            USDC_MARKET_ID,
            IDolomiteStructs.AssetAmount({
                sign: true,
                denomination: IDolomiteStructs.AssetDenomination.Wei,
                ref: IDolomiteStructs.AssetReference.Delta,
                value: totalAmount * CENTS_TO_USDC
            })
        );

        emit BatchRepaid(_batchId, batchDigest, totalAmount, length);
    }


    // ========================================================
    // ==================== Admin Functions ===================
    // ========================================================

    function ownerConfigureMerchant(
        uint256 _merchantId,
        uint256 _verifiedWeeklyRevenue,
        uint256 _maxSpecifiedPercentage,
        uint32 _factorForNewSwipes,
        bool _enabled
    ) external {
        Merchant storage merchant = merchants[_merchantId];

        merchant.verifiedWeeklyRevenue = _verifiedWeeklyRevenue;
        merchant.maxSpecifiedPercentage = _maxSpecifiedPercentage;
        merchant.factorForNewSwipes = _factorForNewSwipes;
        merchant.enabled = _enabled;
        emit MerchantConfigured(_merchantId, _verifiedWeeklyRevenue, _maxSpecifiedPercentage, _factorForNewSwipes, _enabled);
    }

    function ownerSetRelayer(address _relayer, bool _allowed) external onlyDolomiteMarginOwner(msg.sender) {
        _ownerSetRelayer(_relayer, _allowed);
    }

    function ownerSetRainFloat(address _rainFloat) external onlyDolomiteMarginOwner(msg.sender) {
        _ownerSetRainFloat(_rainFloat);
    }

    function ownerSetStewardsVault(
        address _stewardsVaultOwner,
        uint256 _stewardsVaultAccountNumber
    ) external onlyDolomiteMarginOwner(msg.sender) {
        _ownerSetStewardsVault(_stewardsVaultOwner, _stewardsVaultAccountNumber);
    }

    // ========================================================
    // ================= Internal Functions ===================
    // ========================================================

    // ========================================================
    // ==================== View Functions ====================
    // ========================================================

    function calculateBatchDigest(
        uint256 _batchId,
        MerchantRepaymentInfo[] memory _infos
    ) public view returns (bytes32) {
        return keccak256(
            abi.encode(
                SETTLEMENT_TYPE_IDENTIFIER,
                _batchId,
                address(this),
                block.chainid,
                _infos
            )
        );
    }

    // ========================================================
    // ================== Internal Functions ==================
    // ========================================================

    function _ownerSetRelayer(address _relayer, bool _allowed) internal {
        Require.that(
            _relayer != address(0),
            _FILE,
            "Invalid relayer"
        );

        isRelayer[_relayer] = _allowed;

        emit RelayerUpdated(_relayer, _allowed);
    }

    function _ownerSetRainFloat(address _rainFloat) internal {
        Require.that(
            _rainFloat != address(0),
            _FILE,
            "Invalid rain float"
        );

        emit RainFloatUpdated(rainFloat, _rainFloat);
        rainFloat = _rainFloat;
    }

    function _ownerSetStewardsVault(
        address _stewardsVaultOwner,
        uint256 _stewardsVaultAccountNumber
    ) internal {
        Require.that(
            _stewardsVaultOwner != address(0),
            _FILE,
            "Invalid stewards vault owner"
        );

        stewardsVaultOwner = _stewardsVaultOwner;
        stewardsVaultAccountNumber = _stewardsVaultAccountNumber;

        emit StewardsVaultUpdated(_stewardsVaultOwner, _stewardsVaultAccountNumber);
    }

    function _declineAuth(
        bytes32 _authId,
        uint256 _merchantId,
        uint256 _amount,
        bytes32 _authHash,
        bytes32 _paramsHash,
        DeclineReason _reason
    ) internal returns (AuthStatus status, DeclineReason reason) {
        authRecords[_authId] = AuthRecord({
            status: AuthStatus.DECLINED,
            reason: _reason,
            merchantId: _merchantId,
            amount: uint48(_amount),
            authHash: _authHash,
            paramsHash: _paramsHash
        });

        emit AuthDeclined(_authId, _merchantId, _amount, _authHash, _reason);

        return (AuthStatus.DECLINED, _reason);
    }
}
