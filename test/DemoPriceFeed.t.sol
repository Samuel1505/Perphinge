// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import {DemoPriceFeed} from "../src/demo/DemoPriceFeed.sol";

contract DemoPriceFeedTest is Test {
    bytes32 constant ID = bytes32(uint256(1));
    DemoPriceFeed feed;

    event PriceFeedUpdate(bytes32 indexed id, uint64 publishTime, int64 price, uint64 conf);

    function setUp() public {
        feed = new DemoPriceFeed();
    }

    function test_setPriceEmitsPythEventAndIsReadable() public {
        vm.expectEmit(true, false, false, true);
        emit PriceFeedUpdate(ID, uint64(block.timestamp), 3000e8, 0);
        feed.setPrice(ID, 3000e8, -8);
        assertEq(feed.getPriceNoOlderThan(ID, 300).price, 3000e8);
    }

    function test_onlyOwnerCanSet() public {
        vm.prank(address(0xBEEF));
        vm.expectRevert(DemoPriceFeed.OnlyOwner.selector);
        feed.setPrice(ID, 1, -8);
    }

    function test_staleAndUnsetRevert() public {
        vm.expectRevert(DemoPriceFeed.StalePrice.selector);
        feed.getPriceNoOlderThan(ID, 300);
        feed.setPrice(ID, 3000e8, -8);
        vm.warp(block.timestamp + 301);
        vm.expectRevert(DemoPriceFeed.StalePrice.selector);
        feed.getPriceNoOlderThan(ID, 300);
    }
}
