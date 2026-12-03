// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "reactive-lib/src/base/AbstractReactive.sol";
import {IReactive} from "reactive-lib/src/interfaces/IReactive.sol";
import {ISystemContract} from "reactive-lib/src/interfaces/ISystemContract.sol";

/// @title PerpHingeReactive
/// @notice Reactive Omni contract (deployed on Lasna) that watches PerpHinge positions and the ETH/USD price feed
/// on Unichain Sepolia and requests a liquidation callback when a position crosses its liquidation band.
/// @dev Event-driven, no polling: `PositionOpened` stores each position's liquidation price; a price-feed update
/// triggers a bounded scan (MAX_SCAN_PER_PRICE_EVENT) with a rotating cursor so later positions are not starved,
/// requesting at most MAX_CALLBACKS_PER_PRICE_EVENT callbacks. The callback is only a hint: the hook re-checks
/// live health before liquidating. Needs a REACT reserve on the system contract or events stop being delivered.
contract PerpHingeReactive is AbstractReactive {
    uint256 public constant ORIGIN_CHAIN_ID = 1301;
    uint64 public constant CALLBACK_GAS_LIMIT = 300_000;
    uint256 public constant MAX_CALLBACKS_PER_PRICE_EVENT = 5;
    uint256 public constant MAX_SCAN_PER_PRICE_EVENT = 64;

    uint256 private constant BPS = 10_000;
    uint256 private constant MAINTENANCE_MARGIN_BPS = 500;
    uint256 private constant PRICE_SAFETY_BUFFER_BPS = 50;

    bytes32 public constant ETH_USD_FEED_ID = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;
    uint256 public constant POSITION_OPENED_TOPIC =
        uint256(keccak256("PositionOpened(bytes32,address,bool,uint256,uint256,uint8)"));
    uint256 public constant POSITION_CLOSED_TOPIC =
        uint256(keccak256("PositionClosed(bytes32,address,int256,uint256)"));
    uint256 public constant LIQUIDATED_TOPIC = uint256(keccak256("Liquidated(bytes32,address,address,uint256)"));
    uint256 public constant AUTO_LIQUIDATED_TOPIC = uint256(keccak256("AutoLiquidated(bytes32,address)"));
    uint256 public constant PRICE_FEED_UPDATE_TOPIC =
        uint256(keccak256("PriceFeedUpdate(bytes32,uint64,int64,uint64)"));
    uint256 public constant LIQUIDATION_TRIGGERED_TOPIC =
        uint256(keccak256("LiquidationTriggered(bytes32,address,bool,bytes4)"));

    struct TrackedPosition {
        bytes32 poolId;
        address trader;
        bool isLong;
        uint256 size;
        uint256 entryPrice;
        uint256 liquidationPrice;
        uint8 leverage;
        bool active;
        bool callbackPending;
    }

    address public immutable hookAddress;
    address public immutable pythAddress;
    bytes32 public immutable pythFeedId;
    int32 public immutable pythExponent;
    address public callbackAddress;
    address public immutable owner;

    TrackedPosition[] private trackedPositions;
    mapping(bytes32 => uint256) public positionIndex;
    uint256[] private freePositionSlots;
    uint256 public activePositionCount;
    uint256 public liquidationCursor;
    uint64 public lastPricePublishTime;
    uint256 public latestPrice;

    event PriceUpdateProcessed(uint64 indexed publishTime, uint256 price, uint256 callbacksRequested);
    event CallbackAddressChanged(address indexed callbackAddress);

    error InvalidAddress();
    error InvalidPriceExponent();
    error InvalidPosition();
    error OnlyOwner();

    constructor(address hook_, address pyth_, bytes32 pythFeedId_, int32 pythExponent_) {
        if (hook_ == address(0) || pyth_ == address(0) || pythFeedId_ == bytes32(0)) revert InvalidAddress();
        if (pythExponent_ < -18 || pythExponent_ > 18) revert InvalidPriceExponent();

        hookAddress = hook_;
        pythAddress = pyth_;
        pythFeedId = pythFeedId_;
        pythExponent = pythExponent_;
        owner = msg.sender;

        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID, hook_, POSITION_OPENED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID, hook_, POSITION_CLOSED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        SYSTEM.subscribe(ORIGIN_CHAIN_ID, hook_, LIQUIDATED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID, hook_, AUTO_LIQUIDATED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID, pyth_, PRICE_FEED_UPDATE_TOPIC, uint256(pythFeedId_), REACTIVE_IGNORE, REACTIVE_IGNORE
        );
    }

    /// @notice Set the callback contract (owner only) and subscribe to its `LiquidationTriggered` results.
    /// @dev Kept out of the constructor to avoid the RSC <-> callback deployment-address cycle.
    function setCallbackAddress(address callbackAddress_) external {
        if (msg.sender != owner) revert OnlyOwner();
        if (callbackAddress_ == address(0)) revert InvalidAddress();

        if (callbackAddress != address(0)) {
            SYSTEM.unsubscribe(
                ORIGIN_CHAIN_ID,
                callbackAddress,
                LIQUIDATION_TRIGGERED_TOPIC,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );
        }
        callbackAddress = callbackAddress_;
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            callbackAddress_,
            LIQUIDATION_TRIGGERED_TOPIC,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        emit CallbackAddressChanged(callbackAddress_);
    }

    /// @notice Entry point called by the Reactive system contract for every subscribed origin-chain event.
    /// @dev Routes by emitter and topic: position lifecycle (track / untrack), callback results, price updates.
    function react(IReactive.LogRecord calldata log_) external override onlySystem {
        if (log_.chainId != ORIGIN_CHAIN_ID) return;

        if (log_.contractAddress == hookAddress) {
            if (log_.topic0 == POSITION_OPENED_TOPIC) {
                _trackNewPosition(log_);
            } else if (
                log_.topic0 == POSITION_CLOSED_TOPIC || log_.topic0 == LIQUIDATED_TOPIC
                    || log_.topic0 == AUTO_LIQUIDATED_TOPIC
            ) {
                _removeTrackedPosition(log_.topic1, log_.topic2);
            }
            return;
        }

        if (log_.contractAddress == callbackAddress && log_.topic0 == LIQUIDATION_TRIGGERED_TOPIC) {
            _handleCallbackResult(log_);
            return;
        }

        if (
            log_.contractAddress == pythAddress && log_.topic0 == PRICE_FEED_UPDATE_TOPIC
                && bytes32(log_.topic1) == pythFeedId
        ) {
            _handlePriceUpdate(log_);
        }
    }

    /// @notice Estimated liquidation price for a position (5% maintenance margin, no funding).
    /// @dev A first-pass threshold only: funding, rounding and the hook's exact price source can shift real
    /// liquidatability, which is why the hook re-checks before acting. Reverts on invalid inputs.
    function calculateLiquidationPrice(bool isLong, uint256 size, uint256 entryPrice, uint8 leverage)
        public
        pure
        returns (uint256)
    {
        if (size == 0 || entryPrice == 0 || leverage == 0 || leverage > 10) revert InvalidPosition();

        uint256 margin = size / leverage;
        uint256 maintenanceMargin = (size * MAINTENANCE_MARGIN_BPS) / BPS;
        if (margin <= maintenanceMargin) revert InvalidPosition();

        uint256 adversePriceMove = (entryPrice * (margin - maintenanceMargin)) / size;
        return isLong ? entryPrice - adversePriceMove : entryPrice + adversePriceMove;
    }

    /// @notice Tracked position at `index` (including inactive slots that are reused later).
    function getTrackedPosition(uint256 index) external view returns (TrackedPosition memory) {
        return trackedPositions[index];
    }

    /// @notice Number of tracked-position slots (active and reusable).
    function getTrackedPositionCount() external view returns (uint256) {
        return trackedPositions.length;
    }

    function _trackNewPosition(IReactive.LogRecord calldata log_) internal {
        address trader = address(uint160(log_.topic2));
        bytes32 poolId = bytes32(log_.topic1);
        (bool isLong, uint256 size, uint256 entryPrice, uint8 leverage) =
            abi.decode(log_.data, (bool, uint256, uint256, uint8));

        uint256 liquidationPrice = calculateLiquidationPrice(isLong, size, entryPrice, leverage);
        bytes32 key = keccak256(abi.encode(poolId, trader));
        uint256 index = positionIndex[key];

        if (index == 0) {
            if (freePositionSlots.length > 0) {
                index = freePositionSlots[freePositionSlots.length - 1] + 1;
                freePositionSlots.pop();
                positionIndex[key] = index;
            } else {
                trackedPositions.push();
                index = trackedPositions.length;
                positionIndex[key] = index;
            }
            activePositionCount++;
        }

        trackedPositions[index - 1] = TrackedPosition({
            poolId: poolId,
            trader: trader,
            isLong: isLong,
            size: size,
            entryPrice: entryPrice,
            liquidationPrice: liquidationPrice,
            leverage: leverage,
            active: true,
            callbackPending: false
        });
    }

    function _removeTrackedPosition(uint256 poolIdTopic, uint256 traderTopic) internal {
        bytes32 poolId = bytes32(poolIdTopic);
        address trader = address(uint160(traderTopic));
        bytes32 key = keccak256(abi.encode(poolId, trader));
        uint256 index = positionIndex[key];

        if (index == 0) return;
        TrackedPosition storage position = trackedPositions[index - 1];
        if (!position.active) return;

        position.active = false;
        position.callbackPending = false;
        positionIndex[key] = 0;
        freePositionSlots.push(index - 1);
        activePositionCount--;
    }

    function _handleCallbackResult(IReactive.LogRecord calldata log_) internal {
        (bool success,) = abi.decode(log_.data, (bool, bytes4));
        bytes32 key = keccak256(abi.encode(bytes32(log_.topic1), address(uint160(log_.topic2))));
        uint256 index = positionIndex[key];
        if (index == 0) return;

        if (success) {
            _removeTrackedPosition(log_.topic1, log_.topic2);
        } else {
            trackedPositions[index - 1].callbackPending = false;
        }
    }

    /// @dev Ignores non-increasing publish times and non-positive prices, then scans for crossed positions.
    function _handlePriceUpdate(IReactive.LogRecord calldata log_) internal {
        (uint64 publishTime, int64 price,) = abi.decode(log_.data, (uint64, int64, uint64));
        if (publishTime <= lastPricePublishTime || price <= 0) return;

        lastPricePublishTime = publishTime;
        latestPrice = _toWad(uint64(price));
        uint256 callbacksRequested = _requestLiquidations(latestPrice);
        emit PriceUpdateProcessed(publishTime, latestPrice, callbacksRequested);
    }

    /// @dev Bounded, fair scan: starts at `liquidationCursor`, stops after the scan or callback cap, and advances the
    /// cursor by the number of positions scanned so no entry is starved.
    function _requestLiquidations(uint256 price) internal returns (uint256 callbacksRequested) {
        uint256 length = trackedPositions.length;
        if (length == 0 || callbackAddress == address(0)) return 0;

        uint256 scans = length < MAX_SCAN_PER_PRICE_EVENT ? length : MAX_SCAN_PER_PRICE_EVENT;
        uint256 scanned;
        while (scanned < scans && callbacksRequested < MAX_CALLBACKS_PER_PRICE_EVENT) {
            uint256 index = (liquidationCursor + scanned) % length;
            scanned++;

            TrackedPosition storage position = trackedPositions[index];
            if (!position.active || position.callbackPending || !_hasCrossedThreshold(position, price)) continue;

            position.callbackPending = true;
            _requestCallback(position);
            callbacksRequested++;
        }

        liquidationCursor = (liquidationCursor + scanned) % length;
    }

    /// @dev Longs trigger at or below the liquidation price + buffer; shorts at or above it - buffer (0.5% early).
    function _hasCrossedThreshold(TrackedPosition storage position, uint256 price) internal view returns (bool) {
        if (position.isLong) {
            uint256 bufferedThreshold = (position.liquidationPrice * (BPS + PRICE_SAFETY_BUFFER_BPS)) / BPS;
            return price <= bufferedThreshold;
        }

        uint256 bufferedShortThreshold = (position.liquidationPrice * (BPS - PRICE_SAFETY_BUFFER_BPS)) / BPS;
        return price >= bufferedShortThreshold;
    }

    /// @dev Payload's first arg is a placeholder: the callback proxy overwrites it with this RSC's address.
    function _requestCallback(TrackedPosition storage position) internal {
        bytes memory payload = abi.encodeWithSignature(
            "autoLiquidate(address,bytes32,address)", address(0), position.poolId, position.trader
        );
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: ORIGIN_CHAIN_ID, recipient: callbackAddress, gasLimit: CALLBACK_GAS_LIMIT, payload: payload
            })
        );
    }

    function _toWad(uint64 price) internal view returns (uint256) {
        uint32 exponent = uint32(uint256(int256(18 + pythExponent)));
        return uint256(price) * (10 ** exponent);
    }
}
