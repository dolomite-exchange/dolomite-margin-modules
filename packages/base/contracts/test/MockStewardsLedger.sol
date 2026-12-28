// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.13;

import { StewardsLedger } from "../rain/StewardsLedger.sol";


/**
 * @notice Exposes the production ledger operations for local tests, without transferring tokens.
 */
contract MockStewardsLedger is StewardsLedger {
    function configureMerchant(
        uint256 _merchantId,
        uint256 _verifiedWeeklyRevenue,
        uint256 _maxSpecifiedPercentage,
        uint32 _factorForNewSwipes,
        bool _enabled
    ) external {
        _configureMerchant(
            _merchantId,
            _verifiedWeeklyRevenue,
            _maxSpecifiedPercentage,
            _factorForNewSwipes,
            _enabled
        );
    }

    function placeHold(uint256 _merchantId, uint64 _amount) external {
        _placeHold(_merchantId, _amount);
    }

    function releaseHold(uint256 _merchantId, uint64 _amount) external {
        _releaseHold(_merchantId, _amount);
    }

    function openMCA(uint256 _merchantId, uint64 _amount) external {
        _openMCA(_merchantId, _amount);
    }

    function repay(MerchantRepaymentInfo memory _info) external returns (uint256[] memory) {
        return _executeMerchantRepayment(_info);
    }
}
