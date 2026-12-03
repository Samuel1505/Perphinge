// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

library FundingMath {
    uint256 constant WAD = 1e18;
    uint256 constant FUNDING_INTERVAL = 1 hours;

    // Calculate funding rate per USD per second
    // fundingRate = (markPrice - indexPrice) / indexPrice / 24
    // Returns signed funding rate in WAD per second
    function fundingRatePerSecond(uint256 markPrice, uint256 indexPrice) internal pure returns (int256) {
        if (indexPrice == 0) return 0;
        int256 priceDelta = int256(markPrice) - int256(indexPrice);
        // Annualize: divide by 24 hours, then per second
        return (priceDelta * int256(WAD)) / int256(indexPrice) / 24 / 3600;
    }

    // Calculate funding accumulated since last update
    function accruedFunding(
        int256 fundingRatePerSec,
        uint256 elapsed // seconds
    )
        internal
        pure
        returns (int256)
    {
        return fundingRatePerSec * int256(elapsed);
    }

    // Calculate funding payment for a position
    // Positive = position owes funding, Negative = position receives funding
    function positionFundingPayment(
        bool isLong,
        uint256 positionSize, // USD notional in margin token decimals
        int256 fundingDelta // cumulative funding delta since last settle
    )
        internal
        pure
        returns (int256 payment)
    {
        // Longs pay positive funding rate, receive negative
        // Shorts receive positive funding rate, pay negative
        int256 raw = (int256(positionSize) * fundingDelta) / int256(WAD);
        payment = isLong ? raw : -raw;
    }
}
