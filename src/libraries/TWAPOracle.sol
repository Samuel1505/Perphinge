// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title TWAPOracle
/// @notice Time-weighted average price oracle using a ring buffer of tick observations
/// @dev Observation frequency is determined by pool activity and available block timestamps.
library TWAPOracle {
    struct Observation {
        uint32 blockTimestamp;
        int56 tickCumulative;
        bool initialized;
    }

    uint16 constant MAX_OBSERVATIONS = 180; // ring buffer size

    /// @notice Compute time-weighted average tick over the specified duration
    /// @param observations Ring buffer of tick observations
    /// @param currentIndex Index of the most recent observation
    /// @param twapDuration Seconds to look back for the TWAP window
    /// @return avgTick The time-weighted average tick
    function computeTWAP(Observation[180] storage observations, uint16 currentIndex, uint32 twapDuration)
        internal
        view
        returns (int24 avgTick)
    {
        Observation memory current = observations[currentIndex];
        if (!current.initialized) return 0;

        // Not enough time history for the requested TWAP window
        if (current.blockTimestamp < twapDuration) return 0;

        uint32 targetTime = current.blockTimestamp - twapDuration;

        // Search ring buffer for the observation closest to targetTime
        // Walk backwards from currentIndex to find the best match
        uint16 bestIndex = currentIndex;
        uint32 bestTimeDiff = type(uint32).max;
        bool foundOlder = false;

        for (uint16 i = 1; i < MAX_OBSERVATIONS; i++) {
            uint16 idx = (currentIndex + MAX_OBSERVATIONS - i) % MAX_OBSERVATIONS;
            Observation memory obs = observations[idx];

            if (!obs.initialized) break; // No more valid observations

            // Track the observation closest to (but ideally older than) targetTime
            if (obs.blockTimestamp <= targetTime) {
                // Found an observation at or before target time
                uint32 diff = targetTime - obs.blockTimestamp;
                if (!foundOlder || diff < bestTimeDiff) {
                    bestIndex = idx;
                    bestTimeDiff = diff;
                    foundOlder = true;
                }
                break; // First one we find walking backwards is the closest
            } else {
                // This observation is newer than target, keep it as fallback
                uint32 diff = obs.blockTimestamp - targetTime;
                if (diff < bestTimeDiff) {
                    bestIndex = idx;
                    bestTimeDiff = diff;
                }
            }
        }

        // If bestIndex == currentIndex, we only have one observation
        if (bestIndex == currentIndex) return 0;

        Observation memory old = observations[bestIndex];
        uint32 elapsed = current.blockTimestamp - old.blockTimestamp;
        if (elapsed == 0) return 0;

        int56 tickDelta = current.tickCumulative - old.tickCumulative;
        avgTick = int24(tickDelta / int56(int32(elapsed)));
    }
}
