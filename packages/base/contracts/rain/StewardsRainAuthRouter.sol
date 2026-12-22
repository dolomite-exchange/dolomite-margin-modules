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
    uint32 public constant ONE_FACTOR_BPS = 10_000_000;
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
    mapping(uint256 => Merchant) public merchants;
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

        if (merchant.outstandingPrincipal + merchant.existingHolds + _amount > calculateCreditLimit(_merchantId)) {
            return _declineAuth(_authId, _merchantId, _amount, _authHash, paramsHash, DeclineReason.INSUFFICIENT_BALANCE);
        }

        merchant.existingHolds += _amount;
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

        uint32 swipePercentage = uint32(_calculateSwipePercentage(_settlementAmount, merchant.factorForNewSwipes, merchant.verifiedWeeklyRevenue));
        merchant.outstandingPrincipal += _settlementAmount;
        merchant.openSwipesHash = _hashSwipe(
            merchant.openSwipesHash,
            PackedSwipes.packSwipe(
                merchant.swipesCounter++,
                uint48(_settlementAmount),
                uint48(_settlementAmount),
                uint48(_calculateFactorAmount(_settlementAmount, merchant.factorForNewSwipes)),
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

    // ========================================================
    // ================= Internal Functions ===================
    // ========================================================

    function _calculateRepayment(
        uint256 _packed,
        uint256 _verifiedWeeklyRevenue,
        uint256 _repayAmount
    ) internal pure returns (uint256 principalRepaid, uint256 factorRepaid) {
        uint256 principalOutstanding = _packed.getPrincipalOutstanding();
        uint256 factorRate = _packed.getFactorRate();

        uint256 expectedPaymentAmount = _verifiedWeeklyRevenue * _packed.getSwipePercentage() / ONE_FACTOR_BPS;
        uint256 paymentAmount = _repayAmount < expectedPaymentAmount ? _repayAmount : expectedPaymentAmount;

        principalRepaid = paymentAmount * ONE_FACTOR_BPS / factorRate;
        if (principalRepaid > principalOutstanding) {
            // @audit check rounding issues
            principalRepaid = principalOutstanding;
            paymentAmount = principalOutstanding * factorRate / ONE_FACTOR_BPS;
        }

        factorRepaid = paymentAmount - principalRepaid;

        return (principalRepaid, factorRepaid);
    }

    function _calculateOverpayment(
        uint256 _packed,
        uint256 _repayAmount
    ) internal pure returns (uint256 principalRepaid, uint256 factorRepaid) {
        uint256 principalOutstanding = _packed.getPrincipalOutstanding();
        uint256 factorOutstanding = _packed.getFactorOutstanding();

        if (_packed.getDiscountApplied()) {
            Require.that(
                _repayAmount >= principalOutstanding + factorOutstanding,
                _FILE,
                "Must fully repay after discount"
            );

            return (principalOutstanding, factorOutstanding);
        } else if (principalOutstanding != 0) {
            uint256 factorRate = _packed.getFactorRate();
            uint256 paymentToClose = principalOutstanding * factorRate / ONE_FACTOR_BPS;

            uint256 paymentAmount;
            if (_repayAmount >= paymentToClose) {
                paymentAmount = paymentToClose;
                principalRepaid = principalOutstanding;
            } else {
                paymentAmount = _repayAmount;
                principalRepaid = paymentAmount * ONE_FACTOR_BPS / factorRate;
            }

            factorRepaid = paymentAmount - principalRepaid;

            return (principalRepaid, factorRepaid);
        } else {
            return (0, 0);
        }
    }

    function _executeMerchantRepayment(
        MerchantRepaymentInfo memory _info
    ) internal returns (uint256[] memory) {
        Merchant storage merchant = merchants[_info.merchantId];
        uint256 verifiedWeeklyRevenue = merchant.verifiedWeeklyRevenue;

        uint256 totalPrincipalRepaid;
        uint256 totalFactorRepaid;
        bytes32 calculatedHash;

        // do standard repayments
        for (uint256 i; i < _info.swipes.length; ++i) {
            uint256 packed = _info.swipes[i];
            calculatedHash = _hashSwipe(calculatedHash, packed);

            if (_info.repayAmount != 0) {
                (uint256 principalPaid, uint256 factorPaid) = _calculateRepayment(packed, verifiedWeeklyRevenue, _info.repayAmount);

                _info.swipes[i] = packed.decreasePrincipalOutstanding(principalPaid).decreaseFactorOutstanding(factorPaid);

                totalPrincipalRepaid += principalPaid;
                totalFactorRepaid += factorPaid;
                _info.repayAmount -= (principalPaid + factorPaid);
            }
        }

        Require.that(
            merchant.openSwipesHash == calculatedHash,
            _FILE,
            "Invalid open swipes"
        );

        // do overpayments
        for (uint256 i; i < _info.swipes.length && _info.repayAmount != 0; ++i) {
            uint256 packed = _info.swipes[i];
            (uint256 principalPaid, uint256 factorPaid) = _calculateOverpayment(packed, _info.repayAmount);

            _info.swipes[i] = packed.decreasePrincipalOutstanding(principalPaid).decreaseFactorOutstanding(factorPaid);

            totalPrincipalRepaid += principalPaid;
            totalFactorRepaid += factorPaid;
            _info.repayAmount -= (principalPaid + factorPaid);
        }

        // update merchant
        merchant.outstandingPrincipal -= uint48(totalPrincipalRepaid);

        if (_info.isClosureWithWriteoff) {
            _finalizeSwipes(_info.merchantId, _info.swipes, merchant.currentTotalSwipePercentage);

            emit MCAWriteoff(_info.merchantId, merchant.outstandingPrincipal);
            merchant.openSwipesHash = bytes32(0);
            merchant.currentTotalSwipePercentage = 0;
            merchant.outstandingPrincipal = 0;

        } else {
            (merchant.openSwipesHash, merchant.currentTotalSwipePercentage) = _finalizeSwipes(_info.merchantId, _info.swipes, merchant.currentTotalSwipePercentage);
        }


        // @follow-up Emit this event even if it was a writeoff with a 0 repay amount
        emit MerchantRepaid(_info.merchantId, _info.repayAmount, totalPrincipalRepaid, totalFactorRepaid, merchant.outstandingPrincipal);

        // @follow-up Do we want to return the new swipe arrays? Probably makes offchain easier but does add a good bit of gas.
        return _info.swipes;
    }

    // ========================================================
    // ==================== View Functions ====================
    // ========================================================

    function getMerchant(uint256 _merchantId) external view returns (Merchant memory) {
        return merchants[_merchantId];
    }

    /// @notice Returns the expected weekly repayment in cents, capped by the merchant's maximum specified percentage.
    function getExpectedRepaymentAmount(uint256 _merchantId) external view returns (uint256) {
        Merchant storage merchant = merchants[_merchantId];
        uint256 percentage = merchant.currentTotalSwipePercentage < merchant.maxSpecifiedPercentage
            ? merchant.currentTotalSwipePercentage
            : merchant.maxSpecifiedPercentage;

        return merchant.verifiedWeeklyRevenue * percentage / ONE_FACTOR_BPS;
    }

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

    function calculateCreditLimit(
        uint256 _merchantId
    ) public view returns (uint256) {
        Merchant storage merchant = merchants[_merchantId];

        return merchant.verifiedWeeklyRevenue * merchant.maxSpecifiedPercentage * 52 / merchant.factorForNewSwipes;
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

    function _hashSwipe(bytes32 _previousHash, uint256 _packedSwipe) internal pure returns (bytes32 result) {
        // Both words fit in the 64-byte scratch space, so no new memory is allocated.
        assembly {
            mstore(0x00, _previousHash)
            mstore(0x20, _packedSwipe)
            result := keccak256(0x00, 0x40)
        }
    }

    function _finalizeSwipes(
        uint256 _merchantId,
        uint256[] memory _swipes,
        uint32 _currentSwipeTotal
    ) internal returns (bytes32 newHash, uint32 newTotalSwipePercentage) {
        for (uint256 i; i < _swipes.length; ++i) {
            uint256 packed = _swipes[i];

            if (packed.getPrincipalOutstanding() == 0 && packed.getFactorOutstanding() == 0) {
                emit MCAClosed(_merchantId, packed.getSwipeId());
                _currentSwipeTotal -= packed.getSwipePercentage();
                continue;
            }

            Require.that(
                !packed.getDiscountApplied(),
                _FILE,
                "Swipe not closed after discount",
                packed.getSwipeId()
            );

            newHash = _hashSwipe(newHash, packed);
        }

        return (newHash, _currentSwipeTotal);
    }

    function _calculateSwipePercentage(
        uint256 _amount,
        uint256 _factorRate,
        uint256 _verifiedWeeklyRevenue
    ) internal pure returns (uint256) {
        return _amount * _factorRate / _verifiedWeeklyRevenue / 52;
    }

    function _calculateFactorAmount(
        uint256 _amount,
        uint256 _factorRate
    ) internal pure returns (uint256) {
        return _amount * (_factorRate - ONE_FACTOR_BPS) / ONE_FACTOR_BPS;
    }
}
