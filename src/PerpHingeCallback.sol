// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {AbstractCallback} from "reactive-lib/src/base/AbstractCallback.sol";
import {IPayable} from "reactive-lib/src/interfaces/IPayable.sol";

interface IPerpHingeLiquidation {
    function autoLiquidate(bytes32 poolId, address trader) external;
}

/// @title PerpHingeCallback
/// @notice Callback contract deployed on Unichain that receives liquidation calls from Reactive Network
contract PerpHingeCallback is AbstractCallback {
    address public immutable hook;

    event LiquidationTriggered(bytes32 indexed poolId, address indexed trader, bool success, bytes4 errorSelector);

    error InvalidAddress();

    constructor(IPayable callbackProxy_, address reactiveSender_, address hook_)
        AbstractCallback(callbackProxy_, reactiveSender_)
    {
        if (address(callbackProxy_) == address(0) || reactiveSender_ == address(0) || hook_ == address(0)) {
            revert InvalidAddress();
        }
        hook = hook_;
    }

    /// @notice Auto-liquidate a position flagged by RSC
    /// @dev The proxy authenticates the transaction and injects the RSC address as the first argument.
    function autoLiquidate(address reactiveSender_, bytes32 poolId, address trader)
        external
        onlyServiceProvider
        onlyCallbackSender(reactiveSender_)
    {
        bool success;
        bytes4 errorSelector;
        try IPerpHingeLiquidation(hook).autoLiquidate(poolId, trader) {
            success = true;
        } catch (bytes memory returnData) {
            if (returnData.length >= 4) {
                assembly {
                    errorSelector := mload(add(returnData, 32))
                }
            }
        }
        emit LiquidationTriggered(poolId, trader, success, errorSelector);
    }
}
