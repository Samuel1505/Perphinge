// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import "forge-std/Test.sol";

import {PerpHingeReactive} from "../src/PerpHingeReactive.sol";
import {PerpHingeCallback} from "../src/PerpHingeCallback.sol";
import {IReactive} from "reactive-lib/src/interfaces/IReactive.sol";
import {IPayable} from "reactive-lib/src/interfaces/IPayable.sol";
import {PerpMath} from "../src/libraries/PerpMath.sol";
import {MockSystem} from "./mocks/MockSystem.sol";

contract MockLiquidationHook {
    bool public shouldRevert;
    bytes32 public lastPoolId;
    address public lastTrader;

    function setShouldRevert(bool shouldRevert_) external {
        shouldRevert = shouldRevert_;
    }

    function autoLiquidate(bytes32 poolId, address trader) external {
        if (shouldRevert) revert("not liquidatable");
        lastPoolId = poolId;
        lastTrader = trader;
    }
}

contract PerpHingeReactiveTest is Test {
    address private constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address private constant HOOK = address(0x1001);
    address private constant PYTH = address(0x1002);
    address private constant CALLBACK = address(0x1003);
    bytes32 private constant POOL_ID = bytes32(uint256(0xabc));
    uint256 private constant ENTRY_PRICE = 3_000e18;

    MockSystem private system;
    PerpHingeReactive private reactive;

    function setUp() public {
        MockSystem systemImplementation = new MockSystem();
        vm.etch(SYSTEM, address(systemImplementation).code);
        system = MockSystem(payable(SYSTEM));
        reactive =
            new PerpHingeReactive(HOOK, PYTH, 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace, -8);
        reactive.setCallbackAddress(CALLBACK);
    }

    function test_constructorSubscribesToHookPythAndCallback() public view {
        assertEq(system.subscriptionCount(), 6);
    }

    function test_onlySystemCanReact() public {
        IReactive.LogRecord memory log_ = _positionOpened(address(0x2001), true, 1_000e6, ENTRY_PRICE, 10);
        vm.expectRevert();
        reactive.react(log_);
    }

    function test_calculatesLiquidationPriceForLongAndShort() public view {
        assertEq(reactive.calculateLiquidationPrice(true, 1_000e6, ENTRY_PRICE, 10), 2_850e18);
        assertEq(reactive.calculateLiquidationPrice(false, 1_000e6, ENTRY_PRICE, 10), 3_150e18);
    }

    function test_calculatesThresholdsAcrossSupportedLeverage() public view {
        uint256 size = 10_000e6;
        uint256 maintenanceMargin = size * 500 / 10_000;

        for (uint8 leverage = 1; leverage <= 10; leverage++) {
            uint256 margin = size / leverage;
            uint256 adversePriceMove = ENTRY_PRICE * (margin - maintenanceMargin) / size;
            assertEq(
                reactive.calculateLiquidationPrice(true, size, ENTRY_PRICE, leverage), ENTRY_PRICE - adversePriceMove
            );
            assertEq(
                reactive.calculateLiquidationPrice(false, size, ENTRY_PRICE, leverage), ENTRY_PRICE + adversePriceMove
            );
        }
    }

    function test_tracksAndRemovesPosition() public {
        address trader = address(0x2001);
        _react(_positionOpened(trader, true, 1_000e6, ENTRY_PRICE, 10));
        assertEq(reactive.activePositionCount(), 1);

        _react(_positionClosed(trader));
        assertEq(reactive.activePositionCount(), 0);
        assertEq(reactive.positionIndex(keccak256(abi.encode(POOL_ID, trader))), 0);
    }

    function test_removesManualAndAutomaticLiquidations() public {
        address manualTrader = address(0x2001);
        address automaticTrader = address(0x2002);
        _react(_positionOpened(manualTrader, true, 1_000e6, ENTRY_PRICE, 10));
        _react(_positionOpened(automaticTrader, true, 1_000e6, ENTRY_PRICE, 10));

        _react(_positionRemoved(manualTrader, reactive.LIQUIDATED_TOPIC()));
        _react(_positionRemoved(automaticTrader, reactive.AUTO_LIQUIDATED_TOPIC()));

        assertEq(reactive.activePositionCount(), 0);
    }

    function test_doesNotRequestCallbackAboveBufferedThreshold() public {
        _react(_positionOpened(address(0x2001), true, 1_000e6, ENTRY_PRICE, 10));
        _react(_priceUpdate(1, 2_870e18));
        assertEq(system.callbackCount(), 0);
    }

    function test_requestsCallbackOnlyAfterPriceCrossesThreshold() public {
        address trader = address(0x2001);
        _react(_positionOpened(trader, true, 1_000e6, ENTRY_PRICE, 10));
        _react(_priceUpdate(1, 2_840e18));

        assertEq(system.callbackCount(), 1);
        assertTrue(reactive.getTrackedPosition(0).callbackPending);
        assertEq(system.lastCallbackChainId(), 1301);
        assertEq(system.lastCallbackRecipient(), CALLBACK);
        assertEq(system.lastCallbackGasLimit(), reactive.CALLBACK_GAS_LIMIT());

        (address sender, bytes32 poolId, address callbackTrader) =
            abi.decode(_stripSelector(system.lastCallbackPayload()), (address, bytes32, address));
        assertEq(sender, address(0));
        assertEq(poolId, POOL_ID);
        assertEq(callbackTrader, trader);
    }

    function test_requestsCallbackForShortAfterPriceCrossesThreshold() public {
        _react(_positionOpened(address(0x2001), false, 1_000e6, ENTRY_PRICE, 10));
        _react(_priceUpdate(1, 3_160e18));
        assertEq(system.callbackCount(), 1);
    }

    function test_rotatingCursorReachesPositionsBeyondFirstBatch() public {
        for (uint256 i = 1; i <= 8; i++) {
            _react(_positionOpened(address(uint160(0x2000 + i)), true, 1_000e6, ENTRY_PRICE, 10));
        }

        _react(_priceUpdate(1, 2_840e18));
        assertEq(system.callbackCount(), 5);
        assertEq(reactive.liquidationCursor(), 5);

        _react(_priceUpdate(2, 2_840e18));
        assertEq(system.callbackCount(), 8);
        assertEq(reactive.liquidationCursor(), 5);
        (,, address lastTrader) = abi.decode(_stripSelector(system.lastCallbackPayload()), (address, bytes32, address));
        assertEq(lastTrader, address(0x2008));
    }

    function test_crossedPositionBehindFullScanWindowIsStillReached() public {
        uint256 healthy = reactive.MAX_SCAN_PER_PRICE_EVENT() + 6;
        for (uint256 i = 1; i <= healthy; i++) {
            // short positions: liquidate only above ~3150, so a price drop never touches them
            _react(_positionOpened(address(uint160(0x3000 + i)), false, 1_000e6, ENTRY_PRICE, 10));
        }
        address victim = address(0x4001);
        _react(_positionOpened(victim, true, 1_000e6, ENTRY_PRICE, 10));

        // first event scans only the first MAX_SCAN entries, so the victim (last index) is not reached yet
        _react(_priceUpdate(1, 2_840e18));
        assertEq(system.callbackCount(), 0);

        // the rotating cursor must reach it on the next event instead of rescanning the same head
        _react(_priceUpdate(2, 2_840e18));
        assertEq(system.callbackCount(), 1);
        (,, address trader) = abi.decode(_stripSelector(system.lastCallbackPayload()), (address, bytes32, address));
        assertEq(trader, victim);
    }

    function test_failedCallbackResultAllowsRetry() public {
        address trader = address(0x2001);
        _react(_positionOpened(trader, true, 1_000e6, ENTRY_PRICE, 10));
        _react(_priceUpdate(1, 2_840e18));

        IReactive.LogRecord memory result = IReactive.LogRecord({
            chainId: 1301,
            contractAddress: CALLBACK,
            topic0: reactive.LIQUIDATION_TRIGGERED_TOPIC(),
            topic1: uint256(POOL_ID),
            topic2: uint256(uint160(trader)),
            topic3: 0,
            data: abi.encode(false, bytes4(0x12345678)),
            blockNumber: 2,
            opCode: 0,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
        _react(result);

        assertFalse(reactive.getTrackedPosition(0).callbackPending);
        _react(_priceUpdate(2, 2_840e18));
        assertEq(system.callbackCount(), 2);
    }

    function test_successfulCallbackResultRemovesPosition() public {
        address trader = address(0x2001);
        _react(_positionOpened(trader, true, 1_000e6, ENTRY_PRICE, 10));
        _react(_priceUpdate(1, 2_840e18));

        IReactive.LogRecord memory result = IReactive.LogRecord({
            chainId: 1301,
            contractAddress: CALLBACK,
            topic0: reactive.LIQUIDATION_TRIGGERED_TOPIC(),
            topic1: uint256(POOL_ID),
            topic2: uint256(uint160(trader)),
            topic3: 0,
            data: abi.encode(true, bytes4(0)),
            blockNumber: 2,
            opCode: 0,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
        _react(result);

        assertEq(reactive.activePositionCount(), 0);
    }

    function test_rejectsInvalidLeverage() public {
        vm.expectRevert(PerpHingeReactive.InvalidPosition.selector);
        reactive.calculateLiquidationPrice(true, 1_000e6, ENTRY_PRICE, 0);
    }

    function testFuzz_thresholdTracksMaintenanceMargin(uint128 rawSize, uint96 rawEntryPrice, uint8 rawLeverage)
        public
        view
    {
        uint256 size = bound(uint256(rawSize), 10_000, 1e18);
        uint256 entryPrice = bound(uint256(rawEntryPrice), 1e18, 1e24);
        uint8 leverage = uint8(bound(uint256(rawLeverage), 1, 10));
        uint256 margin = size / leverage;
        uint256 longThreshold = reactive.calculateLiquidationPrice(true, size, entryPrice, leverage);
        uint256 shortThreshold = reactive.calculateLiquidationPrice(false, size, entryPrice, leverage);

        assertTrue(PerpMath.isAboveMaintenanceMargin(margin, 0, size));
        uint256 longBreachPrice = longThreshold - entryPrice / 100;
        int256 longPnl = PerpMath.unrealizedPnL(true, size, entryPrice, longBreachPrice);
        assertFalse(PerpMath.isAboveMaintenanceMargin(margin, longPnl, size));

        uint256 shortBreachPrice = shortThreshold + entryPrice / 100;
        int256 shortPnl = PerpMath.unrealizedPnL(false, size, entryPrice, shortBreachPrice);
        assertFalse(PerpMath.isAboveMaintenanceMargin(margin, shortPnl, size));
    }

    function _react(IReactive.LogRecord memory log_) private {
        vm.prank(SYSTEM);
        reactive.react(log_);
    }

    function _positionOpened(address trader, bool isLong, uint256 size, uint256 entryPrice, uint8 leverage)
        private
        view
        returns (IReactive.LogRecord memory)
    {
        return IReactive.LogRecord({
            chainId: 1301,
            contractAddress: HOOK,
            topic0: reactive.POSITION_OPENED_TOPIC(),
            topic1: uint256(POOL_ID),
            topic2: uint256(uint160(trader)),
            topic3: 0,
            data: abi.encode(isLong, size, entryPrice, leverage),
            blockNumber: 1,
            opCode: 0,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
    }

    function _positionClosed(address trader) private view returns (IReactive.LogRecord memory) {
        return IReactive.LogRecord({
            chainId: 1301,
            contractAddress: HOOK,
            topic0: reactive.POSITION_CLOSED_TOPIC(),
            topic1: uint256(POOL_ID),
            topic2: uint256(uint160(trader)),
            topic3: 0,
            data: abi.encode(int256(0), uint256(0)),
            blockNumber: 2,
            opCode: 0,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
    }

    function _positionRemoved(address trader, uint256 topic0) private view returns (IReactive.LogRecord memory) {
        return IReactive.LogRecord({
            chainId: 1301,
            contractAddress: HOOK,
            topic0: topic0,
            topic1: uint256(POOL_ID),
            topic2: uint256(uint160(trader)),
            topic3: 0,
            data: bytes(""),
            blockNumber: 2,
            opCode: 0,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
    }

    function _priceUpdate(uint64 publishTime, uint256 priceWad) private view returns (IReactive.LogRecord memory) {
        uint64 pythPrice = uint64(priceWad / 1e10);
        return IReactive.LogRecord({
            chainId: 1301,
            contractAddress: PYTH,
            topic0: reactive.PRICE_FEED_UPDATE_TOPIC(),
            topic1: uint256(reactive.ETH_USD_FEED_ID()),
            topic2: 0,
            topic3: 0,
            data: abi.encode(publishTime, int64(pythPrice), uint64(0)),
            blockNumber: 3,
            opCode: 0,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
    }

    function _stripSelector(bytes memory payload) private pure returns (bytes memory) {
        bytes memory args = new bytes(payload.length - 4);
        for (uint256 i; i < args.length; i++) {
            args[i] = payload[i + 4];
        }
        return args;
    }
}

contract PerpHingeCallbackTest is Test {
    address private constant CALLBACK_PROXY = address(0x3001);
    address private constant REACTIVE_SENDER = address(0x3002);

    MockLiquidationHook private hook;
    PerpHingeCallback private callback;

    function setUp() public {
        hook = new MockLiquidationHook();
        callback = new PerpHingeCallback(IPayable(payable(CALLBACK_PROXY)), REACTIVE_SENDER, address(hook));
    }

    function test_requiresCallbackProxy() public {
        vm.expectRevert();
        callback.autoLiquidate(REACTIVE_SENDER, bytes32(uint256(1)), address(0x4001));
    }

    function test_requiresAuthorizedReactiveSender() public {
        vm.prank(CALLBACK_PROXY);
        vm.expectRevert();
        callback.autoLiquidate(address(0x9999), bytes32(uint256(1)), address(0x4001));
    }

    function test_forwardsAuthorizedCallback() public {
        bytes32 poolId = bytes32(uint256(1));
        address trader = address(0x4001);
        vm.prank(CALLBACK_PROXY);
        callback.autoLiquidate(REACTIVE_SENDER, poolId, trader);

        assertEq(hook.lastPoolId(), poolId);
        assertEq(hook.lastTrader(), trader);
    }

    function test_emitsFailureWhenHookRejectsLiquidation() public {
        hook.setShouldRevert(true);
        vm.expectEmit(true, true, false, true, address(callback));
        emit PerpHingeCallback.LiquidationTriggered(
            bytes32(uint256(1)), address(0x4001), false, bytes4(keccak256("Error(string)"))
        );

        vm.prank(CALLBACK_PROXY);
        callback.autoLiquidate(REACTIVE_SENDER, bytes32(uint256(1)), address(0x4001));
    }
}
