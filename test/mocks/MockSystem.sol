// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ISystemContract} from "reactive-lib/src/interfaces/ISystemContract.sol";

contract MockSystem is ISystemContract {
    uint256 public subscriptionCount;
    uint256 public callbackCount;
    uint256 public lastCallbackChainId;
    address public lastCallbackRecipient;
    uint64 public lastCallbackGasLimit;
    bytes public lastCallbackPayload;

    event CallbackRequested(uint256 indexed chainId, address indexed recipient, uint64 gasLimit, bytes payload);

    function subscribe(uint256, address, uint256, uint256, uint256, uint256) external override {
        subscriptionCount++;
    }

    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external override {
        subscriptionCount--;
    }

    function requestCallback(CallbackVersion, bytes memory) external override {
        revert("MockSystem: unsupported callback encoding");
    }

    function requestCallbackV_1_0(CallbackConfiguration_V_1_0 memory config_) external override {
        callbackCount++;
        lastCallbackChainId = config_.chainId;
        lastCallbackRecipient = config_.recipient;
        lastCallbackGasLimit = config_.gasLimit;
        lastCallbackPayload = config_.payload;
        emit CallbackRequested(config_.chainId, config_.recipient, config_.gasLimit, config_.payload);
    }

    function debt(address) external pure override returns (uint256) {
        return 0;
    }

    receive() external payable override {}
}
