// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "v4-core/src/types/PoolKey.sol";

interface IPerpHinge {
    enum PositionSide {
        LONG,
        SHORT
    }

    struct Position {
        PositionSide side;
        uint256 size; // notional in margin token decimals (e.g. 6 for USDC)
        uint256 entryPrice; // WAD
        uint256 margin; // collateral in quote token (USDC)
        int256 lastFundingIndex; // cumulative funding at position open
        bool isOpen;
    }

    struct PoolPerp {
        bytes32 pythFeedId; // index price feed
        address marginToken; // collateral token (USDC)
        uint256 openInterestLong; // total long OI in margin token decimals
        uint256 openInterestShort; // total short OI in margin token decimals
        int256 cumulativeFundingPerUSD; // global cumulative funding
        uint256 lastFundingUpdate;
        bool enabled;
    }

    function positions(bytes32 poolId, address trader) external view returns (Position memory);

    function poolPerps(bytes32 poolId) external view returns (PoolPerp memory);

    function openPosition(
        PoolKey calldata key,
        bool isLong,
        uint256 margin,
        uint8 leverage,
        bytes[] calldata pythUpdateData
    ) external payable;

    function closePosition(PoolKey calldata key, bytes[] calldata pythUpdateData) external payable;

    function liquidate(PoolKey calldata key, address trader, bytes[] calldata pythUpdateData) external payable;

    function settleAllFunding(PoolKey calldata key) external;

    function getPositionPnL(PoolKey calldata key, address trader)
        external
        view
        returns (int256 pnl, uint256 currentPrice);

    function isLiquidatable(PoolKey calldata key, address trader) external view returns (bool);
}
