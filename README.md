# PerpHinge

A leveraged-perpetual prototype (Uniswap v4 hook) with **reactive liquidations**: when the price crosses a
position's liquidation band, a Reactive Omni contract on Lasna calls back into the hook on Unichain Sepolia to
liquidate it, with no keeper bot and no polling.

Built for the **Every Second Counts** track of the Reactive Omni Buildathon. **Status: working prototype on testnet; 20 measured end-to-end trails (below).**

## The loop

```text
price update event (Unichain Sepolia)         PerpHingeHook / DemoPriceFeed emit events
  -> RSC `react()` on Lasna (Reactive Omni)    PerpHingeReactive checks tracked positions vs the new price
  -> authenticated callback on Unichain        PerpHingeCallback.autoLiquidate (proxy + injected RSC address checked)
  -> hook re-checks live health and liquidates PerpHingeHook.autoLiquidate is the authority
```

- The RSC stores each position's liquidation price when it sees `PositionOpened`, and requests a callback only
  for positions whose price crossed their band (plus a 0.5% early-trigger buffer). Work per event is bounded
  (64 positions scanned, 5 callbacks) with a rotating cursor so later positions are not starved
  (regression tests with 8 and 70+ positions).
- A callback is only a *hint*: the hook re-checks the live price, funding-adjusted health and open state, and
  rejects stale prices. A false trigger cannot liquidate a healthy position.
- Faster detection shortens how long an unhealthy position stays exposed; it does **not** guarantee bad debt is
  prevented (callback delivery, liquidity and price gaps still matter).

## DEMO price feed (important)

Live Pyth data was not usable for the demo (the testnet feed is not kept fresh and Hermes requires auth), and a
real 5x position would never reach its liquidation price in a demo anyway. So the deployment uses
`src/demo/DemoPriceFeed.sol`: an **owner-controlled, Pyth-compatible demo feed** that emits Pyth's
`PriceFeedUpdate` event. It is not an oracle and must never hold real value. The hook and RSC are unchanged
and accept any Pyth-compatible address (`PYTH` in `.env`). The margin token is also a demo token (`dUSDC`,
open `mint`).

## Deployment (Unichain Sepolia 1301 + Lasna 5318007)

| Contract | Chain | Address | Source verified |
|---|---|---|---|
| DemoPriceFeed (demo only) | Unichain Sepolia | `0xeA66990d8833Ed8556803b91Ebf8A0E857D19131` | [Uniscan](https://sepolia.uniscan.xyz/address/0xeA66990d8833Ed8556803b91Ebf8A0E857D19131) |
| Demo USDC (`dUSDC`) | Unichain Sepolia | `0x5b4f43206E96BA173B95600264a2d9dcEb19Dfe0` | [Uniscan](https://sepolia.uniscan.xyz/address/0x5b4f43206E96BA173B95600264a2d9dcEb19Dfe0) |
| PerpHingeHook | Unichain Sepolia | `0x90297Ab3E82f2C17CA9d2bF9031338d19ca910C0` | [Uniscan](https://sepolia.uniscan.xyz/address/0x90297Ab3E82f2C17CA9d2bF9031338d19ca910C0) |
| PerpHingeCallback | Unichain Sepolia | `0xbc8667cFaf421069319A71EEfCAf4f353BA244ae` | [Uniscan](https://sepolia.uniscan.xyz/address/0xbc8667cFaf421069319A71EEfCAf4f353BA244ae) |
| PerpHingeReactive (RSC) | Lasna | `0x62e325C4aaB5f3808DCAaFb71d932f4E97455368` | [Sourcify (full match)](https://sourcify.dev/server/v2/contract/5318007/0x62e325C4aaB5f3808DCAaFb71d932f4E97455368), [Reactscan page](https://lasna.reactscan.net/address/0x62e325C4aaB5f3808DCAaFb71d932f4E97455368) |

Verification (checked Dec 3, 2026): all five contracts have a **full (creation + runtime) match on Sourcify**,
compiled with solc 0.8.37, optimizer 800 runs, `cancun`. The four Unichain Sepolia contracts are also verified
on Uniscan, and 3 of 4 were confirmed on Blockscout (the callback could not be checked: rate-limited). The Lasna
RSC is verified on Sourcify, which is the route Reactive's docs describe for Lasna; Reactscan is meant to read
that result, but I could not confirm from the command line that the Reactscan page displays it. Re-run with
`script/verify.sh`.

**Source vs deployed.** The git tag `deployed-v1` is the exact source that was deployed and verified. Later commits
only add `forge fmt` formatting, NatSpec comments and a script fix. I compared compiled runtime bytecode before and
after: the hook, callback and demo feed are byte-identical, and the RSC differs only in its metadata hash (comments
changed). The explorers therefore show the `deployed-v1` source for the RSC, which has no NatSpec.

Earlier deployments were abandoned and are not used: a hook/RSC/callback set bound to the real Pyth address, and
an RSC/callback pair with a 1,000,000 callback gas limit (its trails are kept in `evidence/trails.csv` and
`evidence/trail_probe.csv`). The current RSC uses `CALLBACK_GAS_LIMIT = 300_000`; the callback itself used ~120k gas.

## Live trails (real transactions, nothing mocked)

Each trail: demo price set to 3000, a 5x long opened (liquidation price ~2550), RSC confirmed tracking it, then
the demo price dropped to 2500 (origin tx). The RSC `react` on Lasna requested the callback and the callback
liquidated the position (`LiquidationTriggered success=true`). The first 3 of 20 are shown; all 20 with block
numbers, timestamps and wall-clock readings are in `evidence/trails_v2.csv`.

| # | Origin: price drop (Unichain Sepolia) | Reactive: `react` (Lasna) | Callback: `autoLiquidate` (Unichain Sepolia) | Block ts origin / react / callback (s) |
|---|---|---|---|---|
| 1 | `0xd2c025a534abdd19cb820f1f4e6c3a17ee5a57e65c2a5faa0e710b1b0af584f3` (blk 69443496) | `0x43743dbfd9f4f0966ede984954c7b57ad14690a3a725a9a481518a6a9681e96b` (blk 9849456) | `0xe241ef06e098bb1ce7af859c5a59cf631ec830ffc185374da5ff75713bd5128b` (blk 69443498) | 1796295924 / 1796295923 / 1796295926 |
| 2 | `0x370aaa1d083f5a5fe1796f1ae07a1d5f7d2d65b597d69158bb84d2fccde0a52e` (blk 69443562) | `0x3c8b5d46c7bf072025a016b09122ca1f38c83d0def489f0cb8bb2a27d0fe8a5a` (blk 9849518) | `0x92654e07fc03e20f0ba9282d043177a79f1492979fa95ecbfd40d8ba04d99a2e` (blk 69443564) | 1796295990 / 1796295989 / 1796295992 |
| 3 | `0x64d864d983c52343b45e192acad97d3e6c153208edf89cc70a7bab187532a293` (blk 69443591) | `0xe85c4a532b298c3bf99381edb5b0c56d42617c46a9321bb07c3f1b6bfb959a9c` (blk 9849545) | `0x6053a82a766aec4c3e3b48fdb36d49dc3a9bb4163c7759c858b090fb07755d0a` (blk 69443593) | 1796296019 / 1796296018 / 1796296021 |

## Latency (N = 20, all successful; 0 failed attempts in this run)

Reproduce the table with `python3 script/latency.py evidence/trails_v2.csv`.

Samples: 20 successful, 0 failed/incomplete (of 20 attempts)

| Metric | min | p50 | p95 | max |
|---|---|---|---|---|
| origin -> Lasna react (block ts, s) | -1 | -1 | 0 | 0 |
| origin -> callback (block ts, s) | 2 | 2 | 3 | 3 |
| origin -> callback (Unichain blocks) | 2 | 2 | 3 | 3 |
| price tx sent -> callback seen (wall, s, upper bound) | 6.8 | 8.0 | 10.1 | 10.2 |
| price tx receipt -> callback seen (wall, s, upper bound) | 3.6 | 4.7 | 5.8 | 6.6 |

How to read this (limitations of the measurement):
- Unichain Sepolia has 1s blocks, so the callback consistently lands 2-3 blocks after the origin tx.
- **Block timestamps are whole seconds and the two chains' clocks differ by about a second.** The Lasna `react`
  block shows a timestamp at or up to 1s *before* the origin block, so origin->react cannot be resolved below
  ~1s from this data; it only shows react happens within about the same second.
- Wall-clock rows are **upper bounds**: they include tx submission, receipt wait, our 0.5s polling and `cast`
  process start-up, and public-RPC latency. The origin tx here is the demo feed's `setPrice`, not a Pyth update.
- Not compared against a slower (legacy Reactive) system: no such measurement was made, so no speed-up is claimed.
- Cost: one full trail (open + price events + drop + callback + result) consumed ~0.074 REACT from the RSC
  reserve on average (reserve ~1.91 -> ~0.50 over 19 trails).

## Known limitations (observed)

- **The RSC stops being driven when its REACT reserve runs out.** On the previous RSC, the 0.5 REACT reserve hit
  0 (debt ~0.013 REACT) and later `PositionOpened` events were not tracked, so 4 trail attempts failed (kept in
  `evidence/trails.csv`). I first guessed callback billing at the 1M gas limit was the cause; after lowering it
  to 300k a trail still costs ~0.074 REACT, so that guess was not supported. Monitor `reserves()`/`debt()`
  on the system contract and top up before long runs.
- A missed origin event leaves a position untracked by the RSC (no reconciliation yet).
- Demo feed and demo token only; not production oracle behaviour.
- Public RPCs are flaky; the harness retries reads and manages nonces locally.

## Reproduce

```sh
cp .env.example .env   # PRIVATE_KEY (testnet), WETH, USDC, PYTH, then HOOK/REACTIVE/CALLBACK_ADDRESS after deploy
forge build && forge test                                   # 56 tests
forge script script/00a_DeployDemoUSDC.s.sol --rpc-url unichain_sepolia --broadcast
forge script script/00b_DeployDemoFeed.s.sol --rpc-url unichain_sepolia --broadcast   # set PYTH to its address
forge script script/00_DeployHook.s.sol      --rpc-url unichain_sepolia --broadcast   # then mint dUSDC to the hook
DEPLOY_PHASE=reactive       forge script script/01_DeployReactive.s.sol --rpc-url lasna --broadcast
DEPLOY_PHASE=callback       forge script script/01_DeployReactive.s.sol --rpc-url unichain_sepolia --broadcast
DEPLOY_PHASE=configure      forge script script/01_DeployReactive.s.sol --rpc-url lasna --broadcast
DEPLOY_PHASE=configure-hook forge script script/01_DeployReactive.s.sol --rpc-url unichain_sepolia --broadcast
# fund RSC: SYSTEM(0x8888..8888).depositTo(rsc) on Lasna; fund callback: proxy.depositTo(callback) on Unichain Sepolia
python3 script/trail.py 3 evidence/trails.csv               # run live trails and record raw evidence
```

See `docs/OMNI_NOTES.md` for the Omni API notes. Licence: **not yet chosen** (pending the rights holder).
