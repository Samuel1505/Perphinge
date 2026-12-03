// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";

import {PerpHingeHook} from "../src/PerpHingeHook.sol";
import {IPerpHinge} from "../src/interfaces/IPerpHinge.sol";
import {PerpMath} from "../src/libraries/PerpMath.sol";
import {FundingMath} from "../src/libraries/FundingMath.sol";

import {MockPyth} from "./mocks/MockPyth.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

import {PoolManager} from "v4-core/src/PoolManager.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";

contract PerpHingeHookTest is Test {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    // --- Core contracts ---
    PoolManager manager;
    PoolSwapTest swapRouter;
    PoolModifyLiquidityTest modifyLiqRouter;
    PerpHingeHook hook;
    MockPyth mockPyth;

    // --- Tokens ---
    MockERC20 weth;
    MockERC20 usdc;
    Currency currency0;
    Currency currency1;
    address marginToken; // whichever token is USDC

    // --- Pool ---
    PoolKey key;
    PoolId poolId;

    // --- Users ---
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    address reactiveCallback = makeAddr("reactiveCallback");

    // --- Constants ---
    bytes32 constant ETH_FEED = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;
    uint160 constant SQRT_PRICE_1_1 = 79228162514264337593543950336;

    function setUp() public {
        // 1. Deploy PoolManager
        manager = new PoolManager(address(this));

        // 2. Deploy test routers
        swapRouter = new PoolSwapTest(manager);
        modifyLiqRouter = new PoolModifyLiquidityTest(manager);

        // 3. Deploy tokens (WETH=18 decimals, USDC=6 decimals matching production)
        weth = new MockERC20("Wrapped ETH", "WETH", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);

        // 4. Sort by address (currency0 = lower)
        if (address(weth) < address(usdc)) {
            currency0 = Currency.wrap(address(weth));
            currency1 = Currency.wrap(address(usdc));
        } else {
            currency0 = Currency.wrap(address(usdc));
            currency1 = Currency.wrap(address(weth));
        }
        marginToken = address(usdc);

        // 5. Deploy MockPyth — ETH/USD $3000
        mockPyth = new MockPyth();
        mockPyth.setPrice(ETH_FEED, 300000000000, -8); // 3000 * 1e8, expo=-8

        // 6. Deploy hook at address with correct flag bits
        uint160 flags = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG);
        address hookAddr = address(flags ^ (0x4444 << 144));
        deployCodeTo(
            "PerpHingeHook.sol:PerpHingeHook",
            abi.encode(address(manager), address(mockPyth), reactiveCallback, address(this)),
            hookAddr
        );
        hook = PerpHingeHook(hookAddr);

        // 7. Create pool key
        key = PoolKey({currency0: currency0, currency1: currency1, fee: 3000, tickSpacing: 60, hooks: IHooks(hookAddr)});
        poolId = key.toId();

        // Enable pool for perp trading
        hook.enablePool(key, ETH_FEED, marginToken);

        // 8. Initialize pool at 1:1 price
        manager.initialize(key, SQRT_PRICE_1_1);

        // 9. Add full-range liquidity
        _addLiquidity();

        // 10. Setup test users with USDC and approvals
        _setupUser(alice, 100_000e6);
        _setupUser(bob, 100_000e6);
        _setupUser(carol, 100_000e6);

        // 11. Seed hook with USDC to act as counterparty for profitable payouts
        usdc.mint(address(hook), 1_000_000e6);
    }

    function _addLiquidity() internal {
        uint256 amount = 1_000_000e18;
        weth.mint(address(this), amount);
        usdc.mint(address(this), amount);
        weth.approve(address(modifyLiqRouter), type(uint256).max);
        usdc.approve(address(modifyLiqRouter), type(uint256).max);

        modifyLiqRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(60),
                tickUpper: TickMath.maxUsableTick(60),
                liquidityDelta: 100_000e18,
                salt: bytes32(0)
            }),
            ""
        );
    }

    function _setupUser(address user, uint256 amount) internal {
        usdc.mint(user, amount);
        vm.prank(user);
        usdc.approve(address(hook), type(uint256).max);
    }

    function _openPosition(address user, bool isLong, uint256 margin, uint8 leverage) internal {
        bytes[] memory emptyPyth = new bytes[](0);
        vm.prank(user);
        hook.openPosition(key, isLong, margin, leverage, emptyPyth);
    }

    function _closePosition(address user) internal {
        bytes[] memory emptyPyth = new bytes[](0);
        vm.prank(user);
        hook.closePosition(key, emptyPyth);
    }

    function _liquidate(address liquidator, address trader) internal {
        bytes[] memory emptyPyth = new bytes[](0);
        vm.prank(liquidator);
        hook.liquidate(key, trader, emptyPyth);
    }

    function _setEthPrice(int64 price) internal {
        mockPyth.setPrice(ETH_FEED, price, -8);
    }

    function _doSwap(bool zeroForOne, int256 amount) internal {
        // Mint tokens for the swap
        if (zeroForOne) {
            MockERC20(Currency.unwrap(currency0)).mint(address(this), uint256(-amount) * 2);
            MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        } else {
            MockERC20(Currency.unwrap(currency1)).mint(address(this), uint256(-amount) * 2);
            MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
        }

        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amount, // negative = exact input
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    // ============ PerpMath Library Tests ============

    function test_PerpMath_UnrealizedPnL_Long_Profit() public pure {
        // Long $2000, entry $1.0, current $1.1 => 10% gain => +$200
        int256 pnl = PerpMath.unrealizedPnL(true, 2000e18, 1e18, 1.1e18);
        assertEq(pnl, 200e18, "Long PnL should be +$200");
    }

    function test_PerpMath_UnrealizedPnL_Long_Loss() public pure {
        int256 pnl = PerpMath.unrealizedPnL(true, 2000e18, 1e18, 0.9e18);
        assertEq(pnl, -200e18, "Long PnL should be -$200");
    }

    function test_PerpMath_UnrealizedPnL_Short_Profit() public pure {
        int256 pnl = PerpMath.unrealizedPnL(false, 2000e18, 1e18, 0.9e18);
        assertEq(pnl, 200e18, "Short PnL should be +$200");
    }

    function test_PerpMath_UnrealizedPnL_Short_Loss() public pure {
        int256 pnl = PerpMath.unrealizedPnL(false, 2000e18, 1e18, 1.1e18);
        assertEq(pnl, -200e18, "Short PnL should be -$200");
    }

    function test_PerpMath_UnrealizedPnL_RealPrices() public pure {
        // Long $5000 notional, entry $3000, current $3300 (10% up) => $500 profit
        int256 pnl = PerpMath.unrealizedPnL(true, 5000e18, 3000e18, 3300e18);
        assertEq(pnl, 500e18, "Long PnL should be +$500 at real prices");
    }

    function test_PerpMath_IsAboveMaintenanceMargin_Healthy() public pure {
        bool above = PerpMath.isAboveMaintenanceMargin(200e18, 0, 2000e18);
        assertTrue(above, "Should be above maintenance margin");
    }

    function test_PerpMath_IsAboveMaintenanceMargin_Liquidatable() public pure {
        bool above = PerpMath.isAboveMaintenanceMargin(200e18, -150e18, 2000e18);
        assertFalse(above, "Should be below maintenance margin");
    }

    function test_PerpMath_IsAboveMaintenanceMargin_Negative() public pure {
        bool above = PerpMath.isAboveMaintenanceMargin(200e18, -250e18, 2000e18);
        assertFalse(above, "Should be below with negative equity");
    }

    function test_PerpMath_LiquidationFee() public pure {
        uint256 fee = PerpMath.liquidationFee(2000e18);
        assertEq(fee, 50e18, "Liquidation fee should be $50");
    }

    function test_PerpMath_NotionalFromMarginLeverage() public pure {
        uint256 notional = PerpMath.notionalFromMarginLeverage(200e18, 10);
        assertEq(notional, 2000e18, "Notional should be 2000");
    }

    function test_PerpMath_NotionalFromMarginLeverage_1x() public pure {
        uint256 notional = PerpMath.notionalFromMarginLeverage(500e18, 1);
        assertEq(notional, 500e18, "1x leverage = margin");
    }

    function test_PerpMath_NotionalFromMarginLeverage_RevertOver10x() public {
        PerpMathCaller caller = new PerpMathCaller();
        vm.expectRevert("Invalid leverage");
        caller.notionalFromMarginLeverage(200e18, 11);
    }

    function test_PerpMath_NotionalFromMarginLeverage_RevertZero() public {
        PerpMathCaller caller = new PerpMathCaller();
        vm.expectRevert("Invalid leverage");
        caller.notionalFromMarginLeverage(200e18, 0);
    }

    // ============ FundingMath Library Tests ============

    function test_FundingMath_PositiveRate() public pure {
        int256 rate = FundingMath.fundingRatePerSecond(2100e18, 2000e18);
        assertGt(rate, 0, "Funding rate should be positive when mark > index");
    }

    function test_FundingMath_NegativeRate() public pure {
        int256 rate = FundingMath.fundingRatePerSecond(1900e18, 2000e18);
        assertLt(rate, 0, "Funding rate should be negative when mark < index");
    }

    function test_FundingMath_ZeroRate() public pure {
        int256 rate = FundingMath.fundingRatePerSecond(2000e18, 2000e18);
        assertEq(rate, 0, "Funding rate should be zero when mark == index");
    }

    function test_FundingMath_AccruedFunding() public pure {
        int256 rate = FundingMath.fundingRatePerSecond(2100e18, 2000e18);
        int256 accrued = FundingMath.accruedFunding(rate, 3600);
        assertGt(accrued, 0, "Accrued funding should be positive");
    }

    function test_FundingMath_LongPaysPositiveFunding() public pure {
        int256 payment = FundingMath.positionFundingPayment(true, 1000e18, 1e15);
        assertGt(payment, 0, "Long should owe positive funding");
    }

    function test_FundingMath_ShortReceivesPositiveFunding() public pure {
        int256 payment = FundingMath.positionFundingPayment(false, 1000e18, 1e15);
        assertLt(payment, 0, "Short should receive (negative payment)");
    }

    // ============ Constructor & Access Control ============

    function test_Constructor_SetsImmutables() public view {
        assertEq(address(hook.poolManager()), address(manager));
        assertEq(address(hook.pyth()), address(mockPyth));
        assertEq(hook.reactiveCallback(), reactiveCallback);
    }

    function test_Constructor_SetsOwner() public view {
        assertEq(hook.owner(), address(this));
    }

    function test_onlyReactiveCanAutoLiquidate() public {
        vm.expectRevert(PerpHingeHook.OnlyReactiveCallback.selector);
        hook.autoLiquidate(poolId, alice);
    }

    function test_autoLiquidateRejectsStalePythPrice() public {
        _openPosition(alice, true, 1_000e6, 10);
        vm.warp(block.timestamp + 301);

        vm.prank(reactiveCallback);
        vm.expectRevert(PerpHingeHook.StalePythPrice.selector);
        hook.autoLiquidate(poolId, alice);
    }

    // ============ Open Position Tests ============

    function test_openLongPosition() public {
        uint256 margin = 1000e6;
        uint8 leverage = 5;
        uint256 expectedNotional = 5000e6;

        uint256 usdcBefore = usdc.balanceOf(alice);

        _openPosition(alice, true, margin, leverage);

        // Verify position state
        IPerpHinge.Position memory pos = hook.positions(PoolId.unwrap(poolId), alice);
        assertTrue(pos.isOpen, "Position should be open");
        assertEq(uint8(pos.side), uint8(IPerpHinge.PositionSide.LONG), "Should be long");
        assertEq(pos.size, expectedNotional, "Size should be 5000e6");
        assertEq(pos.margin, margin, "Margin should be 1000e6");

        // Verify margin transferred
        assertEq(usdc.balanceOf(alice), usdcBefore - margin, "USDC deducted from alice");

        // Verify OI
        IPerpHinge.PoolPerp memory pp = hook.poolPerps(PoolId.unwrap(poolId));
        assertEq(pp.openInterestLong, expectedNotional, "OI long should increase");
    }

    function test_openShortPosition() public {
        uint256 margin = 500e6;
        uint8 leverage = 3;

        _openPosition(bob, false, margin, leverage);

        IPerpHinge.Position memory pos = hook.positions(PoolId.unwrap(poolId), bob);
        assertTrue(pos.isOpen, "Position should be open");
        assertEq(uint8(pos.side), uint8(IPerpHinge.PositionSide.SHORT), "Should be short");
        assertEq(pos.size, 1500e6, "Size should be 1500e6");

        IPerpHinge.PoolPerp memory pp = hook.poolPerps(PoolId.unwrap(poolId));
        assertEq(pp.openInterestShort, 1500e6, "OI short should increase");
    }

    // ============ Close Position Tests ============

    function test_closeProfitablePosition() public {
        // Alice opens 5x long at $3000
        _openPosition(alice, true, 1000e6, 5); // notional = 5000

        // Price increases 10% to $3300
        _setEthPrice(330000000000); // 3300 * 1e8

        uint256 balBefore = usdc.balanceOf(alice);
        _closePosition(alice);
        uint256 balAfter = usdc.balanceOf(alice);

        // PnL = 5000 * 10% = 500, payout = 1000 + 500 = 1500
        uint256 payout = balAfter - balBefore;
        assertEq(payout, 1500e6, "Alice should receive margin + 50% profit");

        // Position cleared
        IPerpHinge.Position memory pos = hook.positions(PoolId.unwrap(poolId), alice);
        assertFalse(pos.isOpen, "Position should be closed");
    }

    function test_closeLosingPosition() public {
        // Alice opens 5x long at $3000
        _openPosition(alice, true, 1000e6, 5);

        // Price drops 1% to $2970
        _setEthPrice(297000000000); // 2970 * 1e8

        uint256 balBefore = usdc.balanceOf(alice);
        _closePosition(alice);
        uint256 balAfter = usdc.balanceOf(alice);

        // PnL = 5000 * (-1%) = -50, payout = 1000 - 50 = 950
        uint256 payout = balAfter - balBefore;
        assertEq(payout, 950e6, "Alice should receive margin - 5% loss");

        IPerpHinge.Position memory pos = hook.positions(PoolId.unwrap(poolId), alice);
        assertFalse(pos.isOpen, "Position should be closed");
    }

    // ============ Liquidation Tests ============

    function test_liquidateUnderwaterPosition() public {
        // Alice opens 10x long with 100 margin at $3000 → notional = 1000
        _openPosition(alice, true, 100e6, 10);

        // Price drops 10% to $2700 → PnL = 1000 * (-10%) = -100 (wipes margin)
        _setEthPrice(270000000000); // 2700 * 1e8

        uint256 bobBalBefore = usdc.balanceOf(bob);
        _liquidate(bob, alice);
        uint256 bobBalAfter = usdc.balanceOf(bob);

        // Liquidation fee = 1000 * 2.5% = 25
        uint256 liqReward = bobBalAfter - bobBalBefore;
        assertEq(liqReward, 25e6, "Bob should receive liquidation fee");

        // Position cleared
        IPerpHinge.Position memory pos = hook.positions(PoolId.unwrap(poolId), alice);
        assertFalse(pos.isOpen, "Position should be liquidated");

        // Insurance fund got remaining
        uint256 insurance = hook.insuranceFund(poolId);
        assertEq(insurance, 75e6, "Insurance should get remaining margin");
    }

    function test_cannotLiquidateHealthyPosition() public {
        // Alice opens 2x long with 500 margin → notional = 1000
        _openPosition(alice, true, 500e6, 2);

        // No price change — position is healthy
        vm.expectRevert(PerpHingeHook.NotLiquidatable.selector);
        _liquidate(bob, alice);
    }

    // ============ Funding Tests ============

    function test_fundingSettledOnClose() public {
        // Open a position
        _openPosition(alice, true, 1000e6, 5);

        // Advance time by 1 hour so funding can update
        vm.warp(block.timestamp + 3600);

        // Re-set price so it's not stale (MockPyth checks age)
        _setEthPrice(300000000000);

        // Close position — _settleFunding is called internally
        uint256 balBefore = usdc.balanceOf(alice);
        _closePosition(alice);
        uint256 payout = usdc.balanceOf(alice) - balBefore;

        // With TWAP fallback to index price (same), funding rate = 0
        // So payout should equal margin (no PnL, no funding)
        assertEq(payout, 1000e6, "Payout should be margin when no price change");
    }

    // ============ TWAP Tests ============

    function test_twapUpdatesAfterSwap() public {
        uint16 idxBefore = hook.observationIndex(poolId);

        // Advance time so new observation has different timestamp than initialization
        vm.warp(block.timestamp + 12);

        // Do a swap to trigger afterSwap → TWAP update
        _doSwap(true, -0.01 ether);

        uint16 idxAfter = hook.observationIndex(poolId);
        assertGt(idxAfter, idxBefore, "Observation index should increase after swap");
    }

    // ============ OI Cap Test ============

    function test_oiCapEnforced() public {
        // MAX_OPEN_INTEREST_USD = 1_000_000 * 1e6
        // Open a position that exceeds the cap
        // margin = 200_000e6 at 10x = 2_000_000e6 notional > 1_000_000e6 cap
        usdc.mint(alice, 200_000e6); // extra funds
        vm.prank(alice);
        usdc.approve(address(hook), type(uint256).max);

        bytes[] memory emptyPyth = new bytes[](0);
        vm.prank(alice);
        vm.expectRevert(PerpHingeHook.ExceedsOICap.selector);
        hook.openPosition(key, true, 200_000e6, 10, emptyPyth);
    }

    // ============ Fuzz Test ============

    function test_fuzz_pnl(bool isLong, uint128 _margin, uint8 _leverage, uint8 _priceChangePct) public {
        // Bound inputs into uint256 locals to avoid stack corruption of uint8 params
        uint256 margin = bound(uint256(_margin), 10e6, 10_000e6);
        uint256 lev = bound(uint256(_leverage), 1, 10);
        uint256 pctChange = bound(uint256(_priceChangePct), 0, 50);

        // Give user enough USDC
        usdc.mint(alice, margin);
        vm.prank(alice);
        usdc.approve(address(hook), type(uint256).max);

        // Open position at $3000
        _openPosition(alice, isLong, margin, uint8(lev));

        // Apply price change (always profitable direction for the position)
        uint256 newPrice;
        if (isLong) {
            newPrice = 3000 + (3000 * pctChange / 100);
        } else {
            newPrice = 3000 - (3000 * pctChange / 100);
        }
        _setEthPrice(int64(int256(newPrice * 1e8)));

        // Close position
        uint256 balBefore = usdc.balanceOf(alice);
        _closePosition(alice);
        uint256 payout = usdc.balanceOf(alice) - balBefore;

        // Verify PnL math
        uint256 notional = margin * lev;
        uint256 expectedProfit = (notional * pctChange) / 100;
        uint256 expectedPayout = margin + expectedProfit;

        // Payout should match expected (with small rounding tolerance)
        assertApproxEqAbs(payout, expectedPayout, 1, "PnL should match expected");
    }

    // ============ Integration: Full Lifecycle ============

    function test_fullPerpLifecycle() public {
        // 1. Pool already enabled in setUp

        // 2. Alice opens 5x long at $3000, 1000 margin
        _openPosition(alice, true, 1000e6, 5); // notional = 5000

        // 3. Bob opens 10x short at $3000, 100 margin
        _openPosition(bob, false, 100e6, 10); // notional = 1000

        // 4. Advance time by 1 hour
        vm.warp(block.timestamp + 3600);

        // 5. Price increases 10% to $3300
        _setEthPrice(330000000000);

        // 6. Alice closes — should profit
        uint256 aliceBalBefore = usdc.balanceOf(alice);
        _closePosition(alice);
        uint256 alicePayout = usdc.balanceOf(alice) - aliceBalBefore;
        // PnL = 5000 * 10% = 500, payout = 1000 + 500 = 1500
        assertEq(alicePayout, 1500e6, "Alice payout should be 1500");

        // 7. Bob's short is losing: PnL = -(1000 * 10%) = -100 (entire margin)
        //    effectiveMargin = 100 - 100 = 0, maintenance = 1000 * 5% = 50
        //    0 < 50 → liquidatable
        assertTrue(hook.isLiquidatable(key, bob), "Bob should be liquidatable");

        // 8. Carol liquidates Bob
        uint256 carolBalBefore = usdc.balanceOf(carol);
        _liquidate(carol, bob);
        uint256 carolReward = usdc.balanceOf(carol) - carolBalBefore;
        // Liq fee = 1000 * 2.5% = 25
        assertEq(carolReward, 25e6, "Carol should get liquidation fee");

        // 9. All positions cleared
        IPerpHinge.Position memory alicePos = hook.positions(PoolId.unwrap(poolId), alice);
        IPerpHinge.Position memory bobPos = hook.positions(PoolId.unwrap(poolId), bob);
        assertFalse(alicePos.isOpen, "Alice position cleared");
        assertFalse(bobPos.isOpen, "Bob position cleared");

        // Insurance fund should have received remaining from Bob's liquidation
        uint256 insurance = hook.insuranceFund(poolId);
        assertEq(insurance, 75e6, "Insurance fund should have 75");
    }
}

/// @dev Helper to call PerpMath library externally so vm.expectRevert works
contract PerpMathCaller {
    function notionalFromMarginLeverage(uint256 margin, uint8 leverage) external pure returns (uint256) {
        return PerpMath.notionalFromMarginLeverage(margin, leverage);
    }
}
