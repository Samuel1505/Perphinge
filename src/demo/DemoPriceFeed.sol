// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPyth} from "../interfaces/IPyth.sol";

/// @title DemoPriceFeed
/// @notice DEMO ONLY. An owner-controlled, Pyth-compatible price feed for testnet demos so liquidations
/// can be triggered on demand. It is NOT an oracle and must never be used with real funds.
/// Emits the same `PriceFeedUpdate` event as Pyth so the reactive contract's subscription is unchanged.
contract DemoPriceFeed is IPyth {
    event PriceFeedUpdate(bytes32 indexed id, uint64 publishTime, int64 price, uint64 conf);

    error OnlyOwner();
    error InvalidPrice();
    error StalePrice();

    address public immutable owner;
    mapping(bytes32 => IPyth.Price) private _prices;

    constructor() {
        owner = msg.sender;
    }

    /// @notice Set a feed price (e.g. ETH/USD 3000 USD => price 3000e8, expo -8).
    function setPrice(bytes32 id, int64 price, int32 expo) external {
        if (msg.sender != owner) revert OnlyOwner();
        if (price <= 0) revert InvalidPrice();
        _prices[id] = IPyth.Price({price: price, conf: 0, expo: expo, publishTime: block.timestamp});
        emit PriceFeedUpdate(id, uint64(block.timestamp), price, 0);
    }

    function getPriceNoOlderThan(bytes32 id, uint256 age) external view override returns (IPyth.Price memory) {
        IPyth.Price memory p = _prices[id];
        if (p.publishTime == 0 || block.timestamp - p.publishTime > age) revert StalePrice();
        return p;
    }

    function updatePriceFeeds(bytes[] calldata) external payable override {}

    function getUpdateFee(bytes[] calldata) external pure override returns (uint256) {
        return 0;
    }
}
