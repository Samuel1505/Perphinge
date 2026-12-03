# Demo script (target 2:30, hard limit 3:00)

Record it yourself; keep the terminal and a block explorer for each chain visible. Everything below uses
real transactions from the current deployment (addresses in `README.md`). Do not edit or speed up the footage
in a way that hides waiting time.

**0:00-0:20 - The problem.** "A leveraged position that crosses its liquidation price stays exposed until
someone liquidates it. PerpHinge uses a Reactive Omni contract so the price event itself triggers the
liquidation. Faster detection shortens exposure; it does not guarantee bad debt is prevented."

**0:20-0:45 - The loop (show the diagram in the README).** Price event on Unichain Sepolia -> RSC `react()` on
Lasna -> authenticated callback on Unichain -> the hook re-checks live health and liquidates. "The hook is the
authority: a false trigger cannot liquidate a healthy position."

**0:45-1:05 - Honest framing.** "The price feed here is an owner-controlled demo feed and the token is a demo
token, so I can cross the liquidation price on demand. Contracts are testnet only."

**1:05-2:00 - Live run.** In the terminal run `python3 script/trail.py 1 evidence/demo.csv` (about 40s; it opens
a 5x long at 3000, waits for the RSC to track it, then drops the price to 2500). Narrate while it runs.
When it prints the three hashes, open each: the origin `setPrice` on Unichain Sepolia, the `react` on Lasna,
and the callback on Unichain Sepolia with `AutoLiquidated` and `LiquidationTriggered success=true`.

**2:00-2:30 - Numbers.** Show the latency table from the README (N=20, all successful): the callback lands
2-3 Unichain blocks after the origin tx (block-timestamp delta 2-3s; wall-clock upper bound p50 ~4.7s from
the origin receipt, which includes our polling and RPC overhead). Say plainly that block timestamps are whole
seconds with ~1s cross-chain clock skew, and that no comparison against a slower system was measured.

**2:30-2:50 - Close.** Repo is public and open source once the licence is added; evidence CSVs and the harness
are in `evidence/` and `script/`. Mention the limitation: the RSC needs its REACT reserve topped up.

## Checklist before recording
- [ ] RSC reserve and callback reserve are funded (`reserves(address)` on each service contract).
- [ ] No open position left on the hook for the demo wallet (the harness expects none).
- [ ] `.env` is not on screen. Do not show the private key.
- [ ] Explorer tabs open for Unichain Sepolia and Lasna.
