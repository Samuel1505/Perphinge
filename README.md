# PerpHinge

**Perpetual-futures liquidations that react to the price event itself — about two blocks later, with no keeper bot.**

PerpHinge is a leveraged-perpetuals prototype built as a Uniswap v4 hook on **Unichain Sepolia**. A **Reactive Omni** contract
on **Lasna** watches positions and the price feed, and the moment a position crosses its liquidation band it triggers an
authenticated on-chain callback that liquidates it. Built for the **Every Second Counts** track of the Reactive Omni Buildathon.

| | |
|---|---|
| **Track** | Every Second Counts (low-latency DeFi on Unichain Sepolia) |
| **Chains** | Unichain Sepolia (1301) · Reactive Lasna testnet (5318007) |
| **Status** | Working on testnet. **20 of 20** measured end-to-end trails succeeded |
| **Measured** | The callback lands **2–3 Unichain blocks** after the origin price update (block-timestamp delta 2–3 s) |
| **Contracts** | All five deployed and source-verified (Sourcify; Uniscan for the Unichain contracts) |
| **Caveat** | The price feed and margin token are **demo components**: see [Demo components](#demo-components-read-this) |

**Contents:** [Problem](#problem) · [Solution](#solution) · [The loop](#the-loop) · [How it works](#how-it-works) · [What is live](#what-is-live) ·
[Deployment](#deployment) · [Live transaction trails](#live-transaction-trails) · [Latency](#latency-n--20) ·
[Demo components](#demo-components-read-this) · [Repository layout](#repository-layout) · [Run it yourself](#run-it-yourself) ·
[Configuration](#configuration-reference) · [Testing](#testing) · [Limitations](#limitations-and-honest-notes) · [Roadmap](#roadmap) · [Provenance and license](#provenance-and-license)

---

## Problem

In a leveraged perpetual market, a position whose margin falls below the maintenance requirement keeps losing money until
someone liquidates it. Today that "someone" is usually a **keeper bot** that polls prices on a timer and races to submit a
transaction. Every second between the price crossing the line and the liquidation landing is a second the protocol is exposed
to further adverse moves, and a polling interval makes that gap longer and less predictable.

On the previous version of Reactive Network (~7 s blocks), strategies where a few seconds decide the outcome were out of reach.
Reactive Omni's ~1 s blocks and instant finality make an event-driven liquidation trigger practical to attempt.

## Solution

Replace the poller with an **event-driven reactive contract**:

1. When a position opens, the reactive contract (RSC) records its **liquidation price**.
2. When the price feed emits an update, the RSC checks the tracked positions and, only for those that **crossed their band**,
   requests a callback to the origin chain.
3. The callback calls the hook, which **re-checks the live price and the position's health** before liquidating. The hook, not
   the RSC, is the authority, so a stale or false trigger cannot liquidate a healthy position.

No polling loop, no keeper to run, and the trigger is the price event itself.

> **What this does and does not claim.** Faster detection shortens how long an unhealthy position stays exposed. It does **not**
> guarantee that bad debt is prevented: callback delivery, liquidity and price gaps still matter. No comparison against a slower
> system was measured, so no speed-up over alternatives is claimed.

## The loop

```mermaid
sequenceDiagram
    autonumber
    participant Feed as Price feed<br/>(Unichain Sepolia)
    participant RSC as PerpHingeReactive<br/>(Lasna, Reactive Omni)
    participant Proxy as Callback proxy<br/>(Unichain Sepolia)
    participant CB as PerpHingeCallback<br/>(Unichain Sepolia)
    participant Hook as PerpHingeHook<br/>(Unichain Sepolia)

    Hook-->>RSC: PositionOpened event (RSC stores liquidation price)
    Feed-->>RSC: PriceFeedUpdate event
    Note over RSC: react(): scan tracked positions,<br/>find those past their band
    RSC->>Proxy: requestCallbackV_1_0(autoLiquidate, 300k gas)
    Proxy->>CB: autoLiquidate(rscAddress, poolId, trader)
    Note over CB: onlyServiceProvider (proxy)<br/>onlyCallbackSender (injected RSC address)
    CB->>Hook: autoLiquidate(poolId, trader)
    Note over Hook: re-check live price + funding-adjusted health<br/>revert NotLiquidatable if still healthy
    CB-->>RSC: LiquidationTriggered event (result tracked: cleared on success, retry on failure)
```

| Step | Where | What happens |
|---|---|---|
| 1. Origin event | Unichain Sepolia | A `PriceFeedUpdate` is emitted (in the demo, by `DemoPriceFeed.setPrice`). |
| 2. Reactive transaction | Lasna | The system contract calls `PerpHingeReactive.react()`; it finds crossed positions and requests callbacks. |
| 3. Callback | Unichain Sepolia | The Reactive callback proxy calls `PerpHingeCallback.autoLiquidate`, injecting the RSC address as the first argument. |
| 4. Liquidation check | Unichain Sepolia | `PerpHingeHook.autoLiquidate` re-checks health and liquidates, or reverts if the position is healthy. |
| 5. Result | Both | `LiquidationTriggered` is emitted; the RSC subscribes to it and clears (or retries) the tracked position. |

## How it works

### The reactive contract (`src/PerpHingeReactive.sol`)

Deployed on Lasna, subscribes (via `SYSTEM.subscribe`) to events on Unichain Sepolia:

| Subscription | Emitter | Used for |
|---|---|---|
| `PositionOpened` | Hook | Track the position and compute its liquidation price |
| `PositionClosed`, `Liquidated`, `AutoLiquidated` | Hook | Stop tracking the position |
| `PriceFeedUpdate` (ETH/USD feed id) | Price feed | Trigger a scan |
| `LiquidationTriggered` | Callback | Learn the outcome: remove on success, allow retry on failure |

**Liquidation price.** With 5% maintenance margin, a position at leverage `L` is liquidatable after an adverse move of about
`1/L − 5%` from entry (funding and rounding shift the exact point; the hook re-checks):

| Leverage | Adverse move | Long liquidates near (entry 3000) |
|---|---|---|
| 10× | ~5% | 2850 |
| 5× | ~15% | 2550 |
| 2× | ~45% | 1650 |

**Early trigger.** The RSC fires a callback slightly *before* the exact threshold (0.5% buffer) so the callback's travel time
does not turn into extra exposure. The hook's own check decides the outcome.

**Bounded and fair work per event.** Each price event scans at most **64** tracked positions and requests at most **5**
callbacks, starting from a **rotating cursor**, so an event never does unbounded work and later positions are never starved by
earlier ones. Regression tests cover 8 positions (past the first callback batch) and a crossing position hidden behind more
healthy positions than a single scan covers.

### The callback (`src/PerpHingeCallback.sol`)

Authenticates **both** the sender and the origin: `onlyServiceProvider` (the call must come from the Reactive callback proxy) and
`onlyCallbackSender` (the first argument, which the proxy overwrites with the requesting RSC address, must equal the configured
RSC). It then calls the hook inside a `try/catch` and always emits `LiquidationTriggered(poolId, trader, success, errorSelector)`
so failures are recorded rather than swallowed.

### The hook (`src/PerpHingeHook.sol`)

A Uniswap v4 hook (before/after-swap and after-initialize) that implements the perp market: long/short positions up to **10×**
against a margin token, funding based on mark (pool TWAP) vs index (price feed), an insurance fund, and a $1M open-interest cap.
`autoLiquidate` can only be called by the configured callback contract, reads the **live, non-stale** price (300 s freshness),
and reverts with `NotLiquidatable` if the funding-adjusted position is still above maintenance margin.

### Safety properties (and how they are checked)

| Property | Where enforced | Test |
|---|---|---|
| Only the reactive system can call `react()` | `onlySystem` | `test_onlySystemCanReact` |
| Only the callback proxy + known RSC can trigger a liquidation | callback modifiers | `test_requiresCallbackProxy`, `test_requiresAuthorizedReactiveSender` |
| A healthy position is never liquidated | hook re-check | `test_cannotLiquidateHealthyPosition` |
| A stale price is rejected | hook freshness check | `test_autoLiquidateRejectsStalePythPrice` |
| Only the callback contract may call `autoLiquidate` | hook modifier | `test_onlyReactiveCanAutoLiquidate` |
| Work per event is bounded and fair | rotating cursor | `test_rotatingCursorReachesPositionsBeyondFirstBatch`, `test_crossedPositionBehindFullScanWindowIsStillReached` |
| A failed callback can be retried | result handling | `test_failedCallbackResultAllowsRetry` |

## What is live

| Capability | Status |
|---|---|
| Hook, callback and RSC deployed and wired | ✅ Live on Unichain Sepolia + Lasna |
| Source verification | ✅ Sourcify (all five), Uniscan (Unichain contracts) |
| Full loop: origin event → `react` → callback → liquidation | ✅ **20/20** runs succeeded, hashes in `evidence/` |
| Event-driven detection (no polling) | ✅ |
| Unit and fuzz tests | ✅ 56 passing |
| Price source | ⚠️ **Demo feed** (the live Pyth path is supported in code but was not exercised) |
| Margin token | ⚠️ **Demo token** `dUSDC` |
| Reconciliation of a missed event | ❌ Not implemented |
| Frontend | ❌ Out of scope |

## Deployment

All contracts are on **Unichain Sepolia (1301)** except the RSC, which runs on **Reactive Lasna (5318007)**. Rows marked ⚠️ are demo components.

| Contract | Chain | Address | Source verified | Role |
|---|---|---|---|---|
| `PerpHingeHook` | Unichain Sepolia | `0x90297Ab3E82f2C17CA9d2bF9031338d19ca910C0` | [Sourcify](https://sourcify.dev/server/v2/contract/1301/0x90297Ab3E82f2C17CA9d2bF9031338d19ca910C0) ✅ · [Uniscan](https://sepolia.uniscan.xyz/address/0x90297Ab3E82f2C17CA9d2bF9031338d19ca910C0) ✅ | Uniswap v4 perp hook: positions, funding, liquidation authority |
| `PerpHingeCallback` | Unichain Sepolia | `0xbc8667cFaf421069319A71EEfCAf4f353BA244ae` | [Sourcify](https://sourcify.dev/server/v2/contract/1301/0xbc8667cFaf421069319A71EEfCAf4f353BA244ae) ✅ · [Uniscan](https://sepolia.uniscan.xyz/address/0xbc8667cFaf421069319A71EEfCAf4f353BA244ae) ✅ | Receives authenticated callbacks, calls the hook |
| `PerpHingeReactive` (RSC) | Lasna | `0x62e325C4aaB5f3808DCAaFb71d932f4E97455368` | [Sourcify](https://sourcify.dev/server/v2/contract/5318007/0x62e325C4aaB5f3808DCAaFb71d932f4E97455368) ✅ · [Reactscan](https://lasna.reactscan.net/address/0x62e325C4aaB5f3808DCAaFb71d932f4E97455368) | Reactive contract: watches events, requests callbacks |
| `DemoPriceFeed` ⚠️ demo | Unichain Sepolia | `0xeA66990d8833Ed8556803b91Ebf8A0E857D19131` | [Sourcify](https://sourcify.dev/server/v2/contract/1301/0xeA66990d8833Ed8556803b91Ebf8A0E857D19131) ✅ · [Uniscan](https://sepolia.uniscan.xyz/address/0xeA66990d8833Ed8556803b91Ebf8A0E857D19131) ✅ | Owner-controlled Pyth-compatible demo feed |
| `dUSDC` ⚠️ demo | Unichain Sepolia | `0x5b4f43206E96BA173B95600264a2d9dcEb19Dfe0` | [Sourcify](https://sourcify.dev/server/v2/contract/1301/0x5b4f43206E96BA173B95600264a2d9dcEb19Dfe0) ✅ · [Uniscan](https://sepolia.uniscan.xyz/address/0x5b4f43206E96BA173B95600264a2d9dcEb19Dfe0) ✅ | Open-mint demo margin token (6 decimals) |

Reactive/Unichain infrastructure used (not deployed by this project):

| Component | Chain | Address |
|---|---|---|
| Reactive system contract | Lasna | `0x8888888888888888888888888888888888888888` |
| Reactive callback proxy | Unichain Sepolia | `0x775c9B990ADe401060B78D0e98684eEf8d2466C1` |
| Uniswap v4 `PoolManager` | Unichain Sepolia | `0x00B036B58a818B1BC34d502D3fE730Db729e62AC` |

**Verification.** Checked Dec 3, 2026. All five contracts have a **full (creation + runtime) match on Sourcify** (solc 0.8.37,
optimizer 800 runs, `cancun`). The four Unichain contracts are also verified on Uniscan. The Lasna RSC is verified on Sourcify,
which is the route Reactive's docs describe and which Reactscan reads. I could not confirm from the command line that the
Reactscan page renders the source, so check the page when reviewing. Re-run with `script/verify.sh`.

**Source vs deployed.** The git tag `deployed-v1` is the exact source that was deployed and verified. Later commits only add
`forge fmt` formatting, NatSpec comments and a script fix. Compiled runtime bytecode was compared before and after: the hook,
callback and demo feed are byte-identical, and the RSC differs only in its metadata hash. Explorers therefore show the
`deployed-v1` RSC source, which has no NatSpec.

Earlier deployments were abandoned and are unused: a hook/RSC/callback set bound to the real Pyth address, and an RSC/callback
pair with a 1,000,000 callback gas limit (their trails are kept in `evidence/trails.csv` and `evidence/trail_probe.csv`).

## Live transaction trails

Every trail is a real run, nothing mocked: the demo price is set to 3000, a 5× long is opened (liquidation price ≈ 2550), the RSC
is confirmed to be tracking it, then the demo price is dropped to 2500. The first three of 20 are shown; all of them, with
block numbers, timestamps and wall-clock readings, are in [`evidence/trails_v2.csv`](evidence/trails_v2.csv).

| # | 1 · Origin: price update<br>(Unichain Sepolia) | 2 · Reactive: `react()`<br>(Lasna) | 3 · Callback: `autoLiquidate`<br>(Unichain Sepolia) |
|---|---|---|---|
| 1 | [`0xd2c025a5…f584f3`](https://sepolia.uniscan.xyz/tx/0xd2c025a534abdd19cb820f1f4e6c3a17ee5a57e65c2a5faa0e710b1b0af584f3)<br>block 69443496 · ts 1796295924 | [`0x43743dbf…81e96b`](https://lasna.reactscan.net/tx/0x43743dbfd9f4f0966ede984954c7b57ad14690a3a725a9a481518a6a9681e96b)<br>block 9849456 · ts 1796295923 | [`0xe241ef06…d5128b`](https://sepolia.uniscan.xyz/tx/0xe241ef06e098bb1ce7af859c5a59cf631ec830ffc185374da5ff75713bd5128b)<br>block 69443498 · ts 1796295926 |
| 2 | [`0x370aaa1d…e0a52e`](https://sepolia.uniscan.xyz/tx/0x370aaa1d083f5a5fe1796f1ae07a1d5f7d2d65b597d69158bb84d2fccde0a52e)<br>block 69443562 · ts 1796295990 | [`0x3c8b5d46…fe8a5a`](https://lasna.reactscan.net/tx/0x3c8b5d46c7bf072025a016b09122ca1f38c83d0def489f0cb8bb2a27d0fe8a5a)<br>block 9849518 · ts 1796295989 | [`0x92654e07…d99a2e`](https://sepolia.uniscan.xyz/tx/0x92654e07fc03e20f0ba9282d043177a79f1492979fa95ecbfd40d8ba04d99a2e)<br>block 69443564 · ts 1796295992 |
| 3 | [`0x64d864d9…32a293`](https://sepolia.uniscan.xyz/tx/0x64d864d983c52343b45e192acad97d3e6c153208edf89cc70a7bab187532a293)<br>block 69443591 · ts 1796296019 | [`0xe85c4a53…959a9c`](https://lasna.reactscan.net/tx/0xe85c4a532b298c3bf99381edb5b0c56d42617c46a9321bb07c3f1b6bfb959a9c)<br>block 9849545 · ts 1796296018 | [`0x6053a82a…755d0a`](https://sepolia.uniscan.xyz/tx/0x6053a82a766aec4c3e3b48fdb36d49dc3a9bb4163c7759c858b090fb07755d0a)<br>block 69443593 · ts 1796296021 |

Each trail ends with `LiquidationTriggered(success = true)` and the position removed from the RSC's active set.

## Latency (N = 20)

All 20 attempts in this run succeeded (0 failed). Reproduce the table with `python3 script/latency.py evidence/trails_v2.csv`.

| Metric | min | p50 | p95 | max |
|---|---|---|---|---|
| origin -> Lasna react (block ts, s) | -1 | -1 | 0 | 0 |
| origin -> callback (block ts, s) | 2 | 2 | 3 | 3 |
| origin -> callback (Unichain blocks) | 2 | 2 | 3 | 3 |
| price tx sent -> callback seen (wall, s, upper bound) | 6.8 | 8.0 | 10.1 | 10.2 |
| price tx receipt -> callback seen (wall, s, upper bound) | 3.6 | 4.7 | 5.8 | 6.6 |

**How to read this**
- Unichain Sepolia has 1 s blocks, so a callback 2–3 blocks after the origin is the consistent result.
- Block timestamps are whole seconds, and the two chains' clocks differ by about a second. The Lasna `react` block can show a
  timestamp up to 1 s *before* the origin block, so origin → react cannot be resolved below ~1 s from this data.
- The wall-clock rows are **upper bounds**: they include transaction submission, receipt wait, the harness's 0.5 s polling,
  `cast` process start-up and public-RPC latency.
- The origin transaction here is the demo feed's `setPrice`, not a Pyth update.
- **Cost:** a full trail (open, price events, drop, callback, result) used about **0.074 REACT** from the RSC reserve on average;
  the callback itself used about 120k gas on Unichain Sepolia (limit set to 300k).

## Demo components (read this)

Live Pyth data could not be used for the demo: the testnet feed is not kept fresh and the Hermes API requires authentication.
A real 5× position would also never reach its liquidation price during a demo. So the deployment uses:

- **`DemoPriceFeed`** ([`src/demo/DemoPriceFeed.sol`](src/demo/DemoPriceFeed.sol)): an **owner-controlled, Pyth-compatible feed** that
  emits Pyth's `PriceFeedUpdate` event. It is **not an oracle** and must never hold real value.
- **`dUSDC`**: an open-mint demo token used as margin.

The hook and RSC are unchanged and accept any Pyth-compatible address (set by `PYTH` in `.env`), so pointing them at the real
Pyth contract is a configuration change.

## Repository layout

```text
src/
  PerpHingeHook.sol        Uniswap v4 perp hook (positions, funding, liquidation authority)
  PerpHingeReactive.sol    Reactive Omni contract (tracking, band-crossing scan, callback requests)
  PerpHingeCallback.sol    Authenticated callback receiver on Unichain Sepolia
  demo/DemoPriceFeed.sol   Demo-only Pyth-compatible price feed
  libraries/, interfaces/  Perp/funding math, TWAP oracle, Pyth interface
test/                      56 tests: hook, RSC + callback (MockSystem), demo feed
script/
  00a_DeployDemoUSDC.s.sol, 00b_DeployDemoFeed.s.sol   Demo token and feed
  00_DeployHook.s.sol                                  Hook (CREATE2 with mined salt)
  01_DeployReactive.s.sol                              RSC / callback / configuration phases
  trail.py                                             Runs live end-to-end trails, writes evidence CSVs
  latency.py                                           Computes min/p50/p95/max from the CSV
  verify.sh                                            Source verification on Sourcify
evidence/                  Raw CSVs from every live run (including failed attempts)
docs/                      OMNI_NOTES.md (Omni API notes), DEMO_SCRIPT.md
demo-video/                Remotion project for the walkthrough video
BUILDATHON.md, NOTICE.md   Provenance / build log, notices
```

## Run it yourself

**Prerequisites:** [Foundry](https://book.getfoundry.sh/) (tested with forge 1.8.4; solc 0.8.37 is auto-detected), Python 3, `cast`,
a **throwaway testnet key** funded with Unichain Sepolia ETH and Lasna REACT. Never use a key that holds real funds.

```sh
git clone --recurse-submodules <repo-url> && cd PerpHinge
cp .env.example .env        # then fill in PRIVATE_KEY (never commit .env)
forge build && forge test   # 56 tests
```

`.env` needs `PRIVATE_KEY`, `UNICHAIN_SEPOLIA_RPC`, `LASNA_RPC`, and `WETH=0x4200000000000000000000000000000000000006`.
`USDC`, `PYTH`, `HOOK_ADDRESS`, `REACTIVE_ADDRESS`, `CALLBACK_ADDRESS` are filled in as you deploy. Load it with `set -a; . ./.env; set +a`.

**Deploy (in this order; each phase prints the address to record in `.env`)**

```sh
# 1. Demo margin token and demo price feed (Unichain Sepolia)  -> USDC=..., PYTH=...
forge script script/00a_DeployDemoUSDC.s.sol --rpc-url unichain_sepolia --broadcast
forge script script/00b_DeployDemoFeed.s.sol --rpc-url unichain_sepolia --broadcast

# 2. Hook (Unichain Sepolia) -> HOOK_ADDRESS=..., then give it a counterparty balance
forge script script/00_DeployHook.s.sol --rpc-url unichain_sepolia --broadcast
cast send $USDC "mint(address,uint256)" $HOOK_ADDRESS 1000000000000 --private-key $PRIVATE_KEY --rpc-url $UNICHAIN_SEPOLIA_RPC

# 3. Reactive contract (Lasna) -> REACTIVE_ADDRESS=...
DEPLOY_PHASE=reactive forge script script/01_DeployReactive.s.sol --rpc-url lasna --broadcast

# 4. Callback (Unichain Sepolia), bound to the RSC -> CALLBACK_ADDRESS=...
DEPLOY_PHASE=callback forge script script/01_DeployReactive.s.sol --rpc-url unichain_sepolia --broadcast

# 5. Wire both directions
DEPLOY_PHASE=configure      forge script script/01_DeployReactive.s.sol --rpc-url lasna --broadcast
DEPLOY_PHASE=configure-hook forge script script/01_DeployReactive.s.sol --rpc-url unichain_sepolia --broadcast
```

**Fund both sides.** They are paid separately and are not interchangeable:

```sh
# RSC pays for Reactive execution in REACT (Lasna system contract)
cast send 0x8888888888888888888888888888888888888888 "depositTo(address)" $REACTIVE_ADDRESS --value 1ether \
  --private-key $PRIVATE_KEY --rpc-url $LASNA_RPC
# Callback pays destination gas in ETH (Unichain Sepolia callback proxy)
cast send 0x775c9B990ADe401060B78D0e98684eEf8d2466C1 "depositTo(address)" $CALLBACK_ADDRESS --value 0.006ether \
  --private-key $PRIVATE_KEY --rpc-url $UNICHAIN_SEPOLIA_RPC
```

Check reserves and debt with `reserves(address)` / `debt(address)` on the system contract and the proxy. **If the RSC reserve reaches
zero, it silently stops receiving events.**

**Run live trails and measure**

```sh
python3 script/trail.py 3 evidence/my_trails.csv     # N full loops against your deployment (~40 s each)
python3 script/latency.py evidence/my_trails.csv     # min / p50 / p95 / max table
bash script/verify.sh                                # verify the contracts on Sourcify
```

Each trail costs about 0.074 REACT. The wallet must have **no open position** on the hook when a run starts.

## Configuration reference

| Constant | Value | Where | Meaning |
|---|---|---|---|
| `CALLBACK_GAS_LIMIT` | 300,000 | RSC | Gas requested for each callback (the callback used ~120k) |
| `MAX_SCAN_PER_PRICE_EVENT` | 64 | RSC | Positions inspected per price event |
| `MAX_CALLBACKS_PER_PRICE_EVENT` | 5 | RSC | Callbacks requested per price event |
| `PRICE_SAFETY_BUFFER_BPS` | 50 (0.5%) | RSC | Early-trigger buffer |
| `MAINTENANCE_MARGIN_BPS` | 500 (5%) | RSC, hook | Maintenance margin |
| `MAX_LEVERAGE` | 10× | Hook | Maximum leverage |
| Price freshness | 300 s | Hook | Maximum age of the price used to open/close/liquidate |
| `MAX_OPEN_INTEREST_USD` | $1M | Hook | Open-interest cap (6-decimal margin token) |

## Testing

```sh
forge test              # 56 tests: 34 hook, 19 RSC + callback, 3 demo feed (includes fuzz tests)
forge fmt --check       # formatting (used by CI)
```

The RSC and callback are tested with a `MockSystem` etched at `0x8888…8888`, covering subscriptions, authorization, callback
payloads, success/failure results, long and short thresholds across leverage values, and the fairness regressions above. The
real end-to-end behaviour is evidenced by the live trails, not by mocks.

## Limitations and honest notes

- **Demo price and token.** The live trails use the owner-controlled feed. The real Pyth path is supported but was **not
  exercised**: Hermes returned 401 for unauthenticated requests when I tried.
- **The RSC needs a REACT reserve.** On an earlier RSC the 0.5 REACT reserve reached 0 (with ~0.013 REACT of debt) and later
  `PositionOpened` events were not tracked, causing 4 failed attempts (kept in `evidence/trails.csv`). I first guessed the callback
  gas limit was the cause; cutting it from 1M to 300k left the cost per trail near 0.074 REACT, so that guess was not supported.
- **No reconciliation.** If an origin event is missed, that position stays untracked by the RSC until it is reopened.
- **The false-trigger protection is tested locally**, not on the live hook.
- **Timing precision is limited** by whole-second block timestamps and ~1 s cross-chain clock difference (see Latency).
- **The demo video is a produced walkthrough.** The "live run" section replays recorded data and is labelled as such.
- Testnet only; not audited; do not use with real funds.

## Roadmap

- Point the deployment at live Pyth data and run the loop against a real feed.
- Add reconciliation so a missed origin event is detected and repaired.
- Run the same position set against a polling keeper and report a measured comparison.
- Extend the tracker beyond one pool and one feed.

## Provenance and license

PerpHinge existed before the buildathon (per the author), and git cannot show which code predates the event; see
[BUILDATHON.md](BUILDATHON.md) for what was built during the event and the open items. Third-party dependencies and notices are in
[NOTICE.md](NOTICE.md). **License: not yet chosen** (pending the rights holder); until a `LICENSE` file is added, no open-source
license is granted. Omni API notes: [docs/OMNI_NOTES.md](docs/OMNI_NOTES.md). Demo walkthrough script: [docs/DEMO_SCRIPT.md](docs/DEMO_SCRIPT.md).
