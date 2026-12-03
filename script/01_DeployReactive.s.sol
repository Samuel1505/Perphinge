// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {PerpHingeCallback} from "../src/PerpHingeCallback.sol";
import {PerpHingeReactive} from "../src/PerpHingeReactive.sol";
import {IPayable} from "reactive-lib/src/interfaces/IPayable.sol";

interface IReactiveCallbackConfig {
    function setReactiveCallback(address reactiveCallback_) external;
}

/// @title DeployReactive
/// @notice Deploy the RSC and callback, then configure both sides of the callback flow.
contract DeployReactive is Script {
    address constant CALLBACK_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address constant DEFAULT_PYTH = 0x2880aB155794e7179c9eE2e38200202908C17B43;
    bytes32 constant ETH_USD_FEED = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;

    function run() public {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address hookAddress = vm.envAddress("HOOK_ADDRESS");
        string memory phase = vm.envString("DEPLOY_PHASE");

        if (keccak256(bytes(phase)) == keccak256("reactive") || keccak256(bytes(phase)) == keccak256("configure")) {
            require(block.chainid == 5318007, "This phase requires Lasna (5318007)");
        } else if (
            keccak256(bytes(phase)) == keccak256("callback") || keccak256(bytes(phase)) == keccak256("configure-hook")
        ) {
            require(block.chainid == 1301, "This phase requires Unichain Sepolia (1301)");
        }

        vm.startBroadcast(deployerPrivateKey);

        if (keccak256(bytes(phase)) == keccak256("callback")) {
            _deployCallback(hookAddress, vm.envAddress("REACTIVE_ADDRESS"));
        } else if (keccak256(bytes(phase)) == keccak256("reactive")) {
            _deployReactive(hookAddress);
        } else if (keccak256(bytes(phase)) == keccak256("configure")) {
            _configureReactive(vm.envAddress("REACTIVE_ADDRESS"), vm.envAddress("CALLBACK_ADDRESS"));
        } else if (keccak256(bytes(phase)) == keccak256("configure-hook")) {
            _configureHook(hookAddress, vm.envAddress("CALLBACK_ADDRESS"));
        } else {
            revert("Set DEPLOY_PHASE to reactive, callback, configure, or configure-hook");
        }

        vm.stopBroadcast();
    }

    function _deployCallback(address hookAddress, address reactiveAddress) internal {
        PerpHingeCallback callback =
            new PerpHingeCallback(IPayable(payable(CALLBACK_PROXY)), reactiveAddress, hookAddress);
        console.log("PerpHingeCallback deployed at:", address(callback));
        console.log("  callbackProxy:", CALLBACK_PROXY);
        console.log("  authorizedReactiveSender:", reactiveAddress);
        console.log("  hook:", hookAddress);
    }

    function _deployReactive(address hookAddress) internal {
        PerpHingeReactive reactive =
            new PerpHingeReactive(hookAddress, vm.envOr("PYTH", DEFAULT_PYTH), ETH_USD_FEED, -8);
        console.log("PerpHingeReactive deployed at:", address(reactive));
        console.log("  hook (Unichain):", hookAddress);
        console.log("  price feed (Unichain):", vm.envOr("PYTH", DEFAULT_PYTH));
        console.log("  callback recipient must be configured after callback deployment");
    }

    function _configureReactive(address reactiveAddress, address callbackAddress) internal {
        PerpHingeReactive reactive = PerpHingeReactive(payable(reactiveAddress));
        reactive.setCallbackAddress(callbackAddress);
        console.log("PerpHingeReactive callback configured:", callbackAddress);
    }

    function _configureHook(address hookAddress, address callbackAddress) internal {
        IReactiveCallbackConfig(hookAddress).setReactiveCallback(callbackAddress);
        console.log("PerpHingeHook reactive callback configured:", callbackAddress);
    }
}
