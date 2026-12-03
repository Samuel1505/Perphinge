// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IWETH {
    function deposit() external payable;
}

/// @title InitializePool
/// @notice Initializes the Uniswap v4 pool, adds liquidity, and triggers a swap so afterSwap fires.
/// @dev Usage:
///   forge script script/04_InitializePool.s.sol --rpc-url $UNICHAIN_SEPOLIA_RPC --broadcast
contract InitializePool is Script {
    address constant POOL_MANAGER_SEPOLIA = 0x00B036B58a818B1BC34d502D3fE730Db729e62AC;
    address constant POOL_MANAGER_MAINNET = 0x1F98400000000000000000000000000000000004;

    function run() public {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);
        address hookAddr = vm.envAddress("HOOK_ADDRESS");
        address usdc = vm.envAddress("USDC");
        address weth = vm.envAddress("WETH");

        address poolManager = block.chainid == 1301 ? POOL_MANAGER_SEPOLIA : POOL_MANAGER_MAINNET;
        console.log("Chain ID:", block.chainid);
        console.log("Deployer:", deployer);
        console.log("PoolManager:", poolManager);

        // Sort tokens by address
        Currency currency0;
        Currency currency1;
        if (weth < usdc) {
            currency0 = Currency.wrap(weth);
            currency1 = Currency.wrap(usdc);
        } else {
            currency0 = Currency.wrap(usdc);
            currency1 = Currency.wrap(weth);
        }
        console.log("currency0:", Currency.unwrap(currency0));
        console.log("currency1:", Currency.unwrap(currency1));

        PoolKey memory key =
            PoolKey({currency0: currency0, currency1: currency1, fee: 3000, tickSpacing: 60, hooks: IHooks(hookAddr)});

        // ETH/USDC at ~$2500: WETH(18dec) as token0, USDC(6dec) as token1
        // raw price = 2500 * 1e6 / 1e18 = 2.5e-9
        // tick = log_{1.0001}(2.5e-9) ≈ -198060 (nearest multiple of 60)
        int24 initTick = -198060;
        uint160 sqrtPriceX96 = TickMath.getSqrtPriceAtTick(initTick);
        console.log("Init tick:", initTick);
        console.log("sqrtPriceX96:", sqrtPriceX96);

        vm.startBroadcast(pk);

        // 1. Initialize the pool on PoolManager
        int24 resultTick = IPoolManager(poolManager).initialize(key, sqrtPriceX96);
        console.log("Pool initialized at tick:", resultTick);

        // 2. Deploy helper routers (same ones used in our test suite)
        PoolModifyLiquidityTest modifyLiqRouter = new PoolModifyLiquidityTest(IPoolManager(poolManager));
        PoolSwapTest swapRouter = new PoolSwapTest(IPoolManager(poolManager));
        console.log("ModifyLiquidityRouter:", address(modifyLiqRouter));
        console.log("SwapRouter:", address(swapRouter));

        // 3. Wrap 0.005 ETH to WETH for liquidity
        IWETH(weth).deposit{value: 0.005 ether}();
        console.log("Wrapped 0.005 ETH to WETH");

        // 4. Approve tokens for the liquidity router
        IERC20(weth).approve(address(modifyLiqRouter), type(uint256).max);
        IERC20(usdc).approve(address(modifyLiqRouter), type(uint256).max);

        // 5. Add full-range liquidity
        //    At tick -198060 (~$2500), L=2e11 needs ~0.004 WETH + ~10 USDC
        modifyLiqRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(60),
                tickUpper: TickMath.maxUsableTick(60),
                liquidityDelta: 2e11,
                salt: bytes32(0)
            }),
            ""
        );
        console.log("Full-range liquidity added");

        // 6. Approve tokens for the swap router and do a small swap to trigger afterSwap
        IERC20(usdc).approve(address(swapRouter), type(uint256).max);
        IERC20(weth).approve(address(swapRouter), type(uint256).max);

        // Swap 1 USDC -> WETH (zeroForOne=false since WETH is token0, USDC is token1)
        // amountSpecified < 0 = exact input
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: false,
                amountSpecified: -1e6, // 1 USDC exact input
                sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        console.log("Test swap executed - afterSwap triggered, TWAP seeded");

        vm.stopBroadcast();

        console.log("--- Pool is now live ---");
        console.log("Users can trade via the frontend or open positions via scripts");
    }
}
