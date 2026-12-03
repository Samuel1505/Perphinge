// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPyth} from "../../src/interfaces/IPyth.sol";

contract MockPyth is IPyth {
    mapping(bytes32 => int64) private _prices;
    mapping(bytes32 => int32) private _exponents;
    mapping(bytes32 => uint256) private _publishTimes;

    bytes32 constant ETH_FEED = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;
    bytes32 constant USDC_FEED = 0xeaa020c61cc479712813461ce153894a96a6c00b21ed0cfc2798d1f9a9e9c94a;

    function setPrice(bytes32 feedId, int64 price, int32 expo) external {
        _prices[feedId] = price;
        _exponents[feedId] = expo;
        _publishTimes[feedId] = block.timestamp;
    }

    function getPriceNoOlderThan(bytes32 id, uint256 age) external view override returns (IPyth.Price memory) {
        require(block.timestamp - _publishTimes[id] <= age, "Price too stale");
        return IPyth.Price({price: _prices[id], conf: 0, expo: _exponents[id], publishTime: _publishTimes[id]});
    }

    function updatePriceFeeds(bytes[] calldata) external payable override {
        // No-op in mock
    }

    function getUpdateFee(bytes[] calldata) external pure override returns (uint256) {
        return 0; // Free in mock
    }

    // Helper: set ETH/USD price in human terms
    function setEthPrice(uint256 usdPrice) external {
        // e.g. 3000 USD => price = 3000_0000_0000, expo = -8
        _prices[ETH_FEED] = int64(int256(usdPrice * 1e8));
        _exponents[ETH_FEED] = -8;
        _publishTimes[ETH_FEED] = block.timestamp;
    }
}
