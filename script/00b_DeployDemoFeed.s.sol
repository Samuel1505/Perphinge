// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {DemoPriceFeed} from "../src/demo/DemoPriceFeed.sol";

/// @notice DEMO ONLY: deploys the owner-controlled price feed and sets an initial ETH/USD price.
contract DeployDemoFeed is Script {
    bytes32 constant ETH_USD_FEED = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;

    function run() public {
        require(block.chainid == 1301, "Requires Unichain Sepolia (1301)");
        uint256 pk = vm.envUint("PRIVATE_KEY");
        uint256 usd = vm.envOr("DEMO_ETH_PRICE", uint256(3000));
        vm.startBroadcast(pk);
        DemoPriceFeed feed = new DemoPriceFeed();
        feed.setPrice(ETH_USD_FEED, int64(int256(usd * 1e8)), -8);
        console.log("DemoPriceFeed deployed at:", address(feed));
        console.log("Initial ETH/USD (demo):", usd);
        vm.stopBroadcast();
    }
}
