// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/src/types/BeforeSwapDelta.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {IPyth} from "./interfaces/IPyth.sol";
import {IPerpHinge} from "./interfaces/IPerpHinge.sol";
import {PerpMath} from "./libraries/PerpMath.sol";
import {FundingMath} from "./libraries/FundingMath.sol";
import {TWAPOracle} from "./libraries/TWAPOracle.sol";

contract PerpHingeHook is IHooks, IPerpHinge, ReentrancyGuard, Ownable {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    // --- Immutables ---
    IPoolManager public immutable poolManager;
    IPyth public immutable pyth;

    // --- State ---
    mapping(PoolId => mapping(address => Position)) internal _positions;
    mapping(PoolId => PoolPerp) internal _poolPerps;
    mapping(PoolId => TWAPOracle.Observation[180]) public observations;
    mapping(PoolId => uint16) public observationIndex;

    address public reactiveCallback;

    // Insurance fund to cover bad debt
    mapping(PoolId => uint256) public insuranceFund;

    // --- Events ---
    event PositionOpened(
        PoolId indexed poolId, address indexed trader, bool isLong, uint256 size, uint256 price, uint8 leverage
    );

    event PositionClosed(PoolId indexed poolId, address indexed trader, int256 pnl, uint256 payout);

    event Liquidated(PoolId indexed poolId, address indexed trader, address indexed liquidator, uint256 price);

    event AutoLiquidated(PoolId indexed poolId, address indexed trader);

    event FundingUpdated(PoolId indexed poolId, int256 fundingRate, uint256 timestamp);

    event PoolEnabled(PoolId indexed poolId, bytes32 pythFeedId);

    event PoolRegistered(PoolId indexed poolId);

    // --- Errors ---
    error OnlyPoolManager();
    error PositionAlreadyOpen();
    error NoOpenPosition();
    error NotLiquidatable();
    error PoolNotEnabled();
    error ExceedsOICap();
    error OnlyReactiveCallback();
    error StalePythPrice();

    // --- Modifiers ---
    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        _;
    }

    constructor(IPoolManager _manager, address _pyth, address _reactiveCallback, address _owner) Ownable(_owner) {
        poolManager = _manager;
        pyth = IPyth(_pyth);
        reactiveCallback = _reactiveCallback;
    }

    // ============ Hook Callbacks ============

    function beforeInitialize(address, PoolKey calldata, uint160)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4)
    {
        return IHooks.beforeInitialize.selector;
    }

    function afterInitialize(address, PoolKey calldata key, uint160, int24)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4)
    {
        PoolId poolId = key.toId();

        // Initialize TWAP oracle for this pool
        observations[poolId][0] =
            TWAPOracle.Observation({blockTimestamp: uint32(block.timestamp), tickCumulative: 0, initialized: true});
        observationIndex[poolId] = 0;

        emit PoolRegistered(poolId);

        return IHooks.afterInitialize.selector;
    }

    function beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4)
    {
        return IHooks.beforeAddLiquidity.selector;
    }

    function afterAddLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external virtual override onlyPoolManager returns (bytes4, BalanceDelta) {
        return (IHooks.afterAddLiquidity.selector, BalanceDelta.wrap(0));
    }

    function beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4)
    {
        return IHooks.beforeRemoveLiquidity.selector;
    }

    function afterRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external virtual override onlyPoolManager returns (bytes4, BalanceDelta) {
        return (IHooks.afterRemoveLiquidity.selector, BalanceDelta.wrap(0));
    }

    function beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        // beforeSwap is a no-op; perp positions are managed via openPosition/closePosition
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function afterSwap(address, PoolKey calldata key, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4, int128)
    {
        PoolId poolId = key.toId();

        // Always: update TWAP observation
        (, int24 currentTick,,) = poolManager.getSlot0(poolId);
        uint16 idx = observationIndex[poolId];
        TWAPOracle.Observation storage last = observations[poolId][idx];

        if (last.initialized && last.blockTimestamp != uint32(block.timestamp)) {
            uint32 elapsed = uint32(block.timestamp) - last.blockTimestamp;
            uint16 newIdx = (idx + 1) % TWAPOracle.MAX_OBSERVATIONS;
            observations[poolId][newIdx] = TWAPOracle.Observation({
                blockTimestamp: uint32(block.timestamp),
                tickCumulative: last.tickCumulative + int56(currentTick) * int56(int32(elapsed)),
                initialized: true
            });
            observationIndex[poolId] = newIdx;
        }

        // Check if funding interval has passed
        PoolPerp storage pp = _poolPerps[poolId];
        if (pp.enabled) {
            _updateFunding(key);
        }

        return (IHooks.afterSwap.selector, 0);
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4)
    {
        return IHooks.beforeDonate.selector;
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        virtual
        override
        onlyPoolManager
        returns (bytes4)
    {
        return IHooks.afterDonate.selector;
    }

    // ============ Main Perp Functions ============

    /// @notice Open a leveraged long/short using `margin` of the pool's margin token. Emits `PositionOpened`, which the RSC tracks.
    function openPosition(
        PoolKey calldata key,
        bool isLong,
        uint256 margin,
        uint8 leverage,
        bytes[] calldata pythUpdateData
    ) external payable override nonReentrant {
        PoolId poolId = key.toId();
        PoolPerp storage pp = _poolPerps[poolId];
        if (!pp.enabled) revert PoolNotEnabled();

        Position storage pos = _positions[poolId][msg.sender];
        if (pos.isOpen) revert PositionAlreadyOpen();

        // Pay Pyth update fee
        if (pythUpdateData.length > 0) {
            uint256 fee = pyth.getUpdateFee(pythUpdateData);
            pyth.updatePriceFeeds{value: fee}(pythUpdateData);
        }

        // Settle funding before opening
        _updateFunding(key);

        uint256 indexPrice = _getIndexPrice(poolId);
        if (indexPrice == 0) revert StalePythPrice();
        uint256 notional = PerpMath.notionalFromMarginLeverage(margin, leverage);

        // Check OI cap
        if (isLong) {
            if (pp.openInterestLong + notional > PerpMath.MAX_OPEN_INTEREST_USD) revert ExceedsOICap();
        } else {
            if (pp.openInterestShort + notional > PerpMath.MAX_OPEN_INTEREST_USD) revert ExceedsOICap();
        }

        // Transfer margin from user
        IERC20(pp.marginToken).safeTransferFrom(msg.sender, address(this), margin);

        // Create position
        pos.side = isLong ? PositionSide.LONG : PositionSide.SHORT;
        pos.size = notional;
        pos.entryPrice = indexPrice;
        pos.margin = margin;
        pos.lastFundingIndex = pp.cumulativeFundingPerUSD;
        pos.isOpen = true;

        // Update OI
        if (isLong) {
            pp.openInterestLong += notional;
        } else {
            pp.openInterestShort += notional;
        }

        emit PositionOpened(poolId, msg.sender, isLong, notional, indexPrice, leverage);
    }

    /// @notice Close the caller's position at the live price and pay out margin +/- PnL and funding.
    function closePosition(PoolKey calldata key, bytes[] calldata pythUpdateData)
        external
        payable
        override
        nonReentrant
    {
        PoolId poolId = key.toId();
        PoolPerp storage pp = _poolPerps[poolId];
        if (!pp.enabled) revert PoolNotEnabled();

        Position storage pos = _positions[poolId][msg.sender];
        if (!pos.isOpen) revert NoOpenPosition();

        // Pay Pyth update fee
        if (pythUpdateData.length > 0) {
            uint256 fee = pyth.getUpdateFee(pythUpdateData);
            pyth.updatePriceFeeds{value: fee}(pythUpdateData);
        }

        // Settle funding for this position
        _settleFunding(key, msg.sender);

        bool isLong = pos.side == PositionSide.LONG;
        uint256 posSize = pos.size;

        // Calculate PnL and payout in scoped block
        int256 pnl;
        uint256 payout;
        {
            uint256 exitPrice = _getIndexPrice(poolId);
            if (exitPrice == 0) revert StalePythPrice();
            pnl = PerpMath.unrealizedPnL(isLong, posSize, pos.entryPrice, exitPrice);
            int256 payoutSigned = int256(pos.margin) + pnl;
            if (payoutSigned > 0) {
                payout = uint256(payoutSigned);
            }
        }

        // Decrease OI
        if (isLong) {
            pp.openInterestLong -= posSize;
        } else {
            pp.openInterestShort -= posSize;
        }

        // Clear position
        delete _positions[poolId][msg.sender];

        // Transfer payout
        if (payout > 0) {
            IERC20(pp.marginToken).safeTransfer(msg.sender, payout);
        }

        emit PositionClosed(poolId, msg.sender, pnl, payout);
    }

    /// @notice Permissionless liquidation of an unhealthy position at the live price (manual path).
    function liquidate(PoolKey calldata key, address trader, bytes[] calldata pythUpdateData)
        external
        payable
        override
        nonReentrant
    {
        PoolId poolId = key.toId();
        PoolPerp storage pp = _poolPerps[poolId];
        if (!pp.enabled) revert PoolNotEnabled();

        Position storage pos = _positions[poolId][trader];
        if (!pos.isOpen) revert NoOpenPosition();

        // Pay Pyth update fee
        if (pythUpdateData.length > 0) {
            uint256 fee = pyth.getUpdateFee(pythUpdateData);
            pyth.updatePriceFeeds{value: fee}(pythUpdateData);
        }

        _updateFunding(key);

        bool isLong = pos.side == PositionSide.LONG;
        uint256 posSize = pos.size;
        uint256 posMargin = pos.margin;
        uint256 currentPrice = _getIndexPrice(poolId);
        if (currentPrice == 0) revert StalePythPrice();

        // Check liquidation eligibility in scoped block
        {
            int256 pnl = PerpMath.unrealizedPnL(isLong, posSize, pos.entryPrice, currentPrice);
            int256 fundingDelta = pp.cumulativeFundingPerUSD - pos.lastFundingIndex;
            int256 fundingPayment = FundingMath.positionFundingPayment(isLong, posSize, fundingDelta);
            if (PerpMath.isAboveMaintenanceMargin(posMargin, pnl - fundingPayment, posSize)) {
                revert NotLiquidatable();
            }
        }

        // Decrease OI
        if (isLong) {
            pp.openInterestLong -= posSize;
        } else {
            pp.openInterestShort -= posSize;
        }

        // Clear position
        delete _positions[poolId][trader];

        // Distribute margin in scoped block
        {
            uint256 liqFee = PerpMath.liquidationFee(posSize);
            uint256 liquidatorReward = liqFee > posMargin ? posMargin : liqFee;
            if (liquidatorReward > 0) {
                IERC20(pp.marginToken).safeTransfer(msg.sender, liquidatorReward);
            }
            if (posMargin > liquidatorReward) {
                insuranceFund[poolId] += posMargin - liquidatorReward;
            }
        }

        emit Liquidated(poolId, trader, msg.sender, currentPrice);
    }

    /// @notice Liquidate `trader` on behalf of the reactive callback contract.
    /// @dev Only `reactiveCallback` may call. The hook stays the authority: it re-reads the live (non-stale) price and
    /// reverts `NotLiquidatable` if the funding-adjusted position is still healthy, so a stale or false trigger
    /// cannot liquidate a healthy position. Remaining margin goes to the insurance fund.
    function autoLiquidate(PoolId poolId, address trader) external nonReentrant {
        if (msg.sender != reactiveCallback) revert OnlyReactiveCallback();

        PoolPerp storage pp = _poolPerps[poolId];
        if (!pp.enabled) revert PoolNotEnabled();

        Position storage pos = _positions[poolId][trader];
        if (!pos.isOpen) revert NoOpenPosition();

        bool isLong = pos.side == PositionSide.LONG;
        uint256 posSize = pos.size;
        uint256 posMargin = pos.margin;

        // Check liquidation eligibility
        {
            uint256 currentPrice = _getIndexPrice(poolId);
            if (currentPrice == 0) revert StalePythPrice();
            int256 pnl = PerpMath.unrealizedPnL(isLong, posSize, pos.entryPrice, currentPrice);
            int256 fundingDelta = pp.cumulativeFundingPerUSD - pos.lastFundingIndex;
            int256 fundingPayment = FundingMath.positionFundingPayment(isLong, posSize, fundingDelta);
            if (PerpMath.isAboveMaintenanceMargin(posMargin, pnl - fundingPayment, posSize)) {
                revert NotLiquidatable();
            }
        }

        // Decrease OI
        if (isLong) {
            pp.openInterestLong -= posSize;
        } else {
            pp.openInterestShort -= posSize;
        }

        // Clear position
        delete _positions[poolId][trader];

        // For auto liquidations, entire remaining margin goes to insurance fund
        if (posMargin > 0) {
            insuranceFund[poolId] += posMargin;
        }

        emit AutoLiquidated(poolId, trader);
    }

    function enablePool(PoolKey calldata key, bytes32 pythFeedId, address marginToken) external onlyOwner {
        PoolId poolId = key.toId();
        _poolPerps[poolId] = PoolPerp({
            pythFeedId: pythFeedId,
            marginToken: marginToken,
            openInterestLong: 0,
            openInterestShort: 0,
            cumulativeFundingPerUSD: 0,
            lastFundingUpdate: block.timestamp,
            enabled: true
        });

        emit PoolEnabled(poolId, pythFeedId);
    }

    /// @notice Set the callback contract allowed to call `autoLiquidate` (owner only).
    function setReactiveCallback(address _reactiveCallback) external onlyOwner {
        reactiveCallback = _reactiveCallback;
    }

    // ============ View Functions ============

    function positions(bytes32 poolId, address trader) external view override returns (Position memory) {
        return _positions[PoolId.wrap(poolId)][trader];
    }

    function poolPerps(bytes32 poolId) external view override returns (PoolPerp memory) {
        return _poolPerps[PoolId.wrap(poolId)];
    }

    function settleAllFunding(PoolKey calldata key) external override {
        PoolId poolId = key.toId();
        PoolPerp storage pp = _poolPerps[poolId];
        if (!pp.enabled) revert PoolNotEnabled();
        _updateFunding(key);
    }

    function getPositionPnL(PoolKey calldata key, address trader)
        external
        view
        override
        returns (int256 pnl, uint256 currentPrice)
    {
        PoolId poolId = key.toId();
        Position storage pos = _positions[poolId][trader];
        if (!pos.isOpen) return (0, 0);

        currentPrice = _getIndexPrice(poolId);
        bool isLong = pos.side == PositionSide.LONG;
        pnl = PerpMath.unrealizedPnL(isLong, pos.size, pos.entryPrice, currentPrice);

        // Include pending funding
        int256 fundingDelta = _poolPerps[poolId].cumulativeFundingPerUSD - pos.lastFundingIndex;
        pnl -= FundingMath.positionFundingPayment(isLong, pos.size, fundingDelta);
    }

    function isLiquidatable(PoolKey calldata key, address trader) external view override returns (bool) {
        PoolId poolId = key.toId();
        Position storage pos = _positions[poolId][trader];
        if (!pos.isOpen) return false;

        bool isLong = pos.side == PositionSide.LONG;
        uint256 currentPrice = _getIndexPrice(poolId);
        int256 pnl = PerpMath.unrealizedPnL(isLong, pos.size, pos.entryPrice, currentPrice);

        int256 fundingDelta = _poolPerps[poolId].cumulativeFundingPerUSD - pos.lastFundingIndex;
        pnl -= FundingMath.positionFundingPayment(isLong, pos.size, fundingDelta);

        return !PerpMath.isAboveMaintenanceMargin(pos.margin, pnl, pos.size);
    }

    // ============ Internal ============

    function _updateFunding(PoolKey calldata key) internal {
        PoolId poolId = key.toId();
        PoolPerp storage pp = _poolPerps[poolId];

        uint256 elapsed = block.timestamp - pp.lastFundingUpdate;
        if (elapsed < FundingMath.FUNDING_INTERVAL) return;

        // Get mark price from TWAP and index price from Pyth
        uint256 markPrice = _getMarkPrice(poolId);
        uint256 indexPrice = _getIndexPrice(poolId);
        if (markPrice == 0 || indexPrice == 0) return;

        // Compute funding rate per second
        int256 ratePerSec = FundingMath.fundingRatePerSecond(markPrice, indexPrice);
        int256 fundingAccrued = FundingMath.accruedFunding(ratePerSec, elapsed);

        pp.cumulativeFundingPerUSD += fundingAccrued;
        pp.lastFundingUpdate = block.timestamp;

        emit FundingUpdated(poolId, ratePerSec, block.timestamp);
    }

    function _settleFunding(PoolKey calldata key, address trader) internal {
        PoolId poolId = key.toId();
        PoolPerp storage pp = _poolPerps[poolId];
        Position storage pos = _positions[poolId][trader];

        if (!pos.isOpen) return;

        // Update funding first
        _updateFunding(key);

        // Calculate funding delta since position's last settle
        int256 fundingDelta = pp.cumulativeFundingPerUSD - pos.lastFundingIndex;
        bool isLong = pos.side == PositionSide.LONG;
        int256 payment = FundingMath.positionFundingPayment(isLong, pos.size, fundingDelta);

        if (payment > 0) {
            // Position owes funding — deduct from margin
            uint256 owed = uint256(payment);
            if (owed >= pos.margin) {
                pos.margin = 0;
            } else {
                pos.margin -= owed;
            }
        } else if (payment < 0) {
            // Position receives funding — add to margin
            pos.margin += uint256(-payment);
        }

        // Update position's last funding index
        pos.lastFundingIndex = pp.cumulativeFundingPerUSD;
    }

    function _getMarkPrice(PoolId poolId) internal view returns (uint256 priceWAD) {
        // Compute TWAP from last 30 minutes of observations
        uint16 idx = observationIndex[poolId];
        int24 avgTick = TWAPOracle.computeTWAP(observations[poolId], idx, 1800);

        if (avgTick == 0) {
            // No TWAP data yet, fall back to index price
            return _getIndexPrice(poolId);
        }

        // Convert tick to price: price = 1.0001^tick
        // getSqrtPriceAtTick returns sqrtPriceX96 = sqrt(1.0001^tick) * 2^96
        uint160 sqrtPriceX96 = TickMath.getSqrtPriceAtTick(avgTick);

        // price = (sqrtPriceX96 / 2^96)^2 = sqrtPriceX96^2 / 2^192
        // To get WAD: price = sqrtPriceX96^2 * 1e18 / 2^192
        // Use FullMath to avoid overflow: sqrtPrice^2 * 1e18 can exceed uint256
        uint256 sqrtPrice = uint256(sqrtPriceX96);
        priceWAD = FullMath.mulDiv(sqrtPrice, sqrtPrice * 1e18, uint256(1) << 192);

        // If price is 0 (extreme tick), fall back to index
        if (priceWAD == 0) {
            return _getIndexPrice(poolId);
        }
    }

    function _getIndexPrice(PoolId poolId) internal view returns (uint256 priceWAD) {
        PoolPerp storage pp = _poolPerps[poolId];
        if (pp.pythFeedId == bytes32(0)) return 0;

        // Use try/catch so afterSwap never reverts due to stale Pyth data.
        // User-facing functions (openPosition, closePosition, liquidate) guard
        // against indexPrice == 0 by reverting StalePythPrice after this call.
        try pyth.getPriceNoOlderThan(pp.pythFeedId, 300) returns (IPyth.Price memory price) {
            if (price.price <= 0) return 0;
            return _convertPythToWAD(price.price, price.expo);
        } catch {
            return 0;
        }
    }

    function _convertPythToWAD(int64 price, int32 expo) internal pure returns (uint256) {
        uint256 absPrice = uint256(uint64(price));
        if (expo >= 0) {
            return absPrice * (10 ** (18 + uint32(expo)));
        } else {
            uint32 absExpo = uint32(-expo);
            if (absExpo <= 18) {
                return absPrice * (10 ** (18 - absExpo));
            } else {
                return absPrice / (10 ** (absExpo - 18));
            }
        }
    }
}
