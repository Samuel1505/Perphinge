// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {MockERC20} from "../test/mocks/MockERC20.sol";
import {PerpHingeHook} from "../src/PerpHingeHook.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";

contract DeployTestUSDC is Script {
    // Pass HOOK_ADDRESS via env: HOOK_ADDRESS=0x... forge script ...
    address constant WETH = 0x4200000000000000000000000000000000000006;
    bytes32 constant ETH_USD_FEED = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;

    function run() public {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);
        address HOOK = vm.envAddress("HOOK_ADDRESS");

        vm.startBroadcast(pk);

        // 1. Deploy mintable test USDC (6 decimals)
        MockERC20 tUSDC = new MockERC20("Test USDC", "tUSDC", 6);
        console.log("tUSDC deployed at:", address(tUSDC));

        // 2. Mint 100,000 tUSDC to wallet (for trading)
        tUSDC.mint(deployer, 100_000 * 1e6);
        console.log("Minted 100,000 tUSDC to wallet");

        // 3. Mint 1,000,000 tUSDC to hook (counterparty balance)
        tUSDC.mint(HOOK, 1_000_000 * 1e6);
        console.log("Minted 1,000,000 tUSDC to hook (counterparty)");

        // 4. Build pool key with tUSDC (tokens must be sorted)
        Currency currency0;
        Currency currency1;
        if (address(tUSDC) < WETH) {
            currency0 = Currency.wrap(address(tUSDC));
            currency1 = Currency.wrap(WETH);
        } else {
            currency0 = Currency.wrap(WETH);
            currency1 = Currency.wrap(address(tUSDC));
        }

        PoolKey memory key =
            PoolKey({currency0: currency0, currency1: currency1, fee: 3000, tickSpacing: 60, hooks: IHooks(HOOK)});

        // 5. Enable perp trading for this pool
        PerpHingeHook(HOOK).enablePool(key, ETH_USD_FEED, address(tUSDC));
        console.log("Pool enabled with tUSDC as margin token");

        console.log("--- Update frontend with these values ---");
        console.log("USDC_ADDRESS:", address(tUSDC));
        console.log("currency0:", Currency.unwrap(currency0));
        console.log("currency1:", Currency.unwrap(currency1));

        vm.stopBroadcast();
    }
}
