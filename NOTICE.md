# Notice

PerpHinge is a hackathon prototype for testnets only. It is not audited and must not be used with real funds.

- **Demo components:** `DemoPriceFeed` is an owner-controlled price feed and `dUSDC` is an open-mint token.
  Both exist only to make the demo reproducible.
- **No license has been chosen yet.** Until the rights holder adds a LICENSE file, no open-source license
  is granted; SPDX headers in individual files are not a substitute. See `BUILDATHON.md`.
- **Third-party dependencies** (git submodules in `lib/`, see `.gitmodules`), each under its own license:
  Uniswap v4-core / v4-periphery, OpenZeppelin Contracts, Foundry forge-std, and Reactive Network
  `reactive-lib-omni` (pinned at commit `3ade0dcf1d27e67e5783ef807e73a1b9e0c0cce8`).
- Pyth price-feed interface is reproduced only as an interface (`src/interfaces/IPyth.sol`).
