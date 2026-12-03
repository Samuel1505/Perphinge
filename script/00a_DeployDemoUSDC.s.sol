// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {MockERC20} from "../test/mocks/MockERC20.sol";

/// @notice Deploys a clearly-labelled DEMO margin token (6 decimals, open mint) on Unichain Sepolia.
/// Run before 00_DeployHook, which needs USDC. Not a real USDC.
contract DeployDemoUSDC is Script {
    function run() public {
        require(block.chainid == 1301, "Requires Unichain Sepolia (1301)");
        uint256 pk = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(pk);
        MockERC20 token = new MockERC20("Demo USDC (PerpHinge)", "dUSDC", 6);
        token.mint(vm.addr(pk), 100_000 * 1e6);
        console.log("dUSDC deployed at:", address(token));
        vm.stopBroadcast();
    }
}
