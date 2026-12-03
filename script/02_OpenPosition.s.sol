// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {PerpHingeHook} from "../src/PerpHingeHook.sol";
import {IPerpHinge} from "../src/interfaces/IPerpHinge.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title OpenPosition
/// @notice Demonstration script: approve USDC, open a 5x long ETH position, print PnL
/// @dev Usage:
///   HOOK_ADDRESS=0x... USDC=0x... WETH=0x... \
///   forge script script/02_OpenPosition.s.sol --rpc-url $UNICHAIN_RPC --broadcast
contract OpenPosition is Script {
    using PoolIdLibrary for PoolKey;

    function run() public {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address hookAddr = vm.envAddress("HOOK_ADDRESS");
        address usdc = vm.envAddress("USDC");
        address weth = vm.envAddress("WETH");

        PerpHingeHook hook = PerpHingeHook(hookAddr);
        address trader = vm.addr(deployerPrivateKey); // positions are keyed by the broadcasting account

        // Build pool key (tokens sorted by address)
        Currency currency0;
        Currency currency1;
        if (weth < usdc) {
            currency0 = Currency.wrap(weth);
            currency1 = Currency.wrap(usdc);
        } else {
            currency0 = Currency.wrap(usdc);
            currency1 = Currency.wrap(weth);
        }

        PoolKey memory key =
            PoolKey({currency0: currency0, currency1: currency1, fee: 3000, tickSpacing: 60, hooks: IHooks(hookAddr)});

        PoolId poolId = key.toId();
        uint256 margin = 100e6; // $100 USDC (6 decimals for real USDC)
        uint8 leverage = 5;

        vm.startBroadcast(deployerPrivateKey);

        // 1. Approve USDC for hook
        IERC20(usdc).approve(hookAddr, margin);
        console.log("Approved USDC for hook");

        // 2. Open 5x long position (no Pyth update data — use cached price)
        bytes[] memory pythData = new bytes[](0);
        hook.openPosition(key, true, margin, leverage, pythData);
        console.log("Position opened: 5x long ETH");
        console.log("  Margin:", margin);
        console.log("  Notional:", margin * leverage);

        vm.stopBroadcast();

        // 3. Read position details (view calls, no broadcast needed)
        IPerpHinge.Position memory pos = hook.positions(PoolId.unwrap(poolId), trader);
        console.log("--- Position Details ---");
        console.log("  Entry price (WAD):", pos.entryPrice);
        console.log("  Size (WAD):", pos.size);
        console.log("  Margin:", pos.margin);
        console.log("  Is open:", pos.isOpen);

        // 4. Get current PnL
        (int256 pnl, uint256 currentPrice) = hook.getPositionPnL(key, trader);
        console.log("--- Current PnL ---");
        console.log("  Current price (WAD):", currentPrice);
        console.log("  PnL (WAD):");
        if (pnl >= 0) {
            console.log("    +", uint256(pnl));
        } else {
            console.log("    -", uint256(-pnl));
        }
    }
}
