// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {PerpHingeHook} from "../src/PerpHingeHook.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

contract DeployHook is Script {
    // Unichain Sepolia (chain 1301)
    address constant POOL_MANAGER_SEPOLIA = 0x00B036B58a818B1BC34d502D3fE730Db729e62AC;

    // Pyth on Unichain
    // Default: real Pyth on Unichain Sepolia. Override with env PYTH (e.g. DemoPriceFeed for demos).
    address constant DEFAULT_PYTH = 0x2880aB155794e7179c9eE2e38200202908C17B43;

    // Forge's deterministic CREATE2 deployer (used by `new Contract{salt:}`)
    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    // Pyth feed IDs
    bytes32 constant ETH_USD_FEED = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;

    // Required hook flags: AFTER_INITIALIZE | BEFORE_SWAP | AFTER_SWAP
    uint160 constant HOOK_FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG);

    uint160 constant ALL_HOOK_MASK = uint160((1 << 14) - 1);

    function run() public {
        require(block.chainid == 1301, "DeployHook requires Unichain Sepolia (1301)");
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);
        address reactiveCallback = vm.envOr("REACTIVE_CALLBACK", address(0));
        address PYTH = vm.envOr("PYTH", DEFAULT_PYTH);
        address usdc = vm.envAddress("USDC");
        address weth = vm.envAddress("WETH");

        address poolManager = POOL_MANAGER_SEPOLIA;
        console.log("Chain ID:", block.chainid);
        console.log("Deployer:", deployer);
        console.log("PoolManager:", poolManager);

        // Mine salt BEFORE broadcast — Forge routes CREATE2 through deterministic deployer
        bytes memory creationCode = type(PerpHingeHook).creationCode;
        bytes memory constructorArgs = abi.encode(poolManager, PYTH, reactiveCallback, deployer);
        bytes32 salt = _mineSalt(CREATE2_DEPLOYER, creationCode, constructorArgs, HOOK_FLAGS);

        console.log("Predicted hook:", _predict(CREATE2_DEPLOYER, creationCode, constructorArgs, salt));
        vm.startBroadcast(deployerPrivateKey);

        // Deploy via CREATE2 — pass deployer as owner so we retain onlyOwner access
        address predicted = _predict(CREATE2_DEPLOYER, creationCode, constructorArgs, salt);
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, creationCode, constructorArgs));
        require(ok && predicted.code.length > 0, "CREATE2 hook deployment failed");
        PerpHingeHook hook = PerpHingeHook(payable(predicted));

        console.log("PerpHingeHook deployed at:", address(hook));
        console.log("Hook flags valid:", _verifyFlags(address(hook)));

        // Build pool key (tokens must be sorted: currency0 < currency1)
        Currency currency0;
        Currency currency1;
        if (weth < usdc) {
            currency0 = Currency.wrap(weth);
            currency1 = Currency.wrap(usdc);
        } else {
            currency0 = Currency.wrap(usdc);
            currency1 = Currency.wrap(weth);
        }

        PoolKey memory key = PoolKey({
            currency0: currency0, currency1: currency1, fee: 3000, tickSpacing: 60, hooks: IHooks(address(hook))
        });

        // Enable perp trading for this pool
        hook.enablePool(key, ETH_USD_FEED, usdc);
        console.log("Pool enabled for perp trading");

        vm.stopBroadcast();
    }

    function _mineSalt(address deployer, bytes memory creationCode, bytes memory constructorArgs, uint160 flags)
        internal
        pure
        returns (bytes32)
    {
        bytes memory initCode = abi.encodePacked(creationCode, constructorArgs);
        bytes32 initCodeHash = keccak256(initCode);

        for (uint256 i = 0; i < 100_000; i++) {
            bytes32 salt = bytes32(i);
            address predicted =
                address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash)))));

            if (uint160(predicted) & ALL_HOOK_MASK == flags) {
                return salt;
            }
        }
        revert("Could not find valid salt within 100k iterations");
    }

    function _predict(address d, bytes memory c, bytes memory a, bytes32 salt) internal pure returns (address) {
        return address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), d, salt, keccak256(abi.encodePacked(c, a))))))
        );
    }

    function _verifyFlags(address hookAddr) internal pure returns (bool) {
        return uint160(hookAddr) & ALL_HOOK_MASK == HOOK_FLAGS;
    }
}
