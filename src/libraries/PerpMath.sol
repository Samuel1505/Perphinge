// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

library PerpMath {
    uint256 constant WAD = 1e18;
    uint256 constant MAX_LEVERAGE = 10; // 10x max
    uint256 constant MAINTENANCE_MARGIN_BPS = 500; // 5%
    uint256 constant LIQUIDATION_FEE_BPS = 250; // 2.5% to liquidator
    uint256 constant MAX_OPEN_INTEREST_USD = 1_000_000 * 1e6; // $1M OI cap (6-decimal USDC)
    uint256 constant BPS = 10_000;

    // Calculate unrealized PnL
    // pnl = notional * (currentPrice - entryPrice) / entryPrice
    function unrealizedPnL(
        bool isLong,
        uint256 positionSize, // USD notional in margin token decimals
        uint256 entryPrice, // WAD
        uint256 currentPrice // WAD
    )
        internal
        pure
        returns (int256 pnl)
    {
        if (entryPrice == 0) return 0;
        int256 priceDelta = int256(currentPrice) - int256(entryPrice);
        pnl = (int256(positionSize) * priceDelta) / int256(entryPrice);
        if (!isLong) pnl = -pnl;
    }

    // Check if position meets maintenance margin
    function isAboveMaintenanceMargin(uint256 margin, int256 pnl, uint256 positionSize) internal pure returns (bool) {
        int256 effectiveMargin = int256(margin) + pnl;
        if (effectiveMargin <= 0) return false;
        uint256 maintenanceRequired = (positionSize * MAINTENANCE_MARGIN_BPS) / BPS;
        return uint256(effectiveMargin) >= maintenanceRequired;
    }

    // Liquidation fee for liquidator
    function liquidationFee(uint256 positionSize) internal pure returns (uint256) {
        return (positionSize * LIQUIDATION_FEE_BPS) / BPS;
    }

    // Calculate notional from margin and leverage
    function notionalFromMarginLeverage(uint256 margin, uint8 leverage) internal pure returns (uint256) {
        require(leverage >= 1 && leverage <= MAX_LEVERAGE, "Invalid leverage");
        return margin * leverage;
    }
}
