# Buildathon provenance and build log

Entry: **Every Second Counts** track, Reactive Omni Buildathon (Nov 5 - Dec 5, 2026).

## Pre-existing vs buildathon work

PerpHinge existed before this buildathon (per the author). The repository's git history starts with a single
initial commit made during the event, so **git cannot show which code predates it**. Nothing here relabels
old work as new. The split below is based on what the changes in this repository actually are.

**Pre-existing (per the author; not verifiable from git history here)**
- Uniswap v4 perpetual hook (`src/PerpHingeHook.sol`), `src/libraries/*`, and the original tests/scripts for them.

**Built during the buildathon (visible in this repo)**
- Port of `PerpHingeReactive` / `PerpHingeCallback` to the Reactive Omni interfaces, plus event-driven
  detection (liquidation price stored on `PositionOpened`, callbacks only on band crossing, bounded
  rotating-cursor scan) and its tests, including starvation regressions.
- `src/demo/DemoPriceFeed.sol` (demo-only, Pyth-compatible) and deploy scripts `00a`, `00b`.
- Fix to hook CREATE2 deployment in `script/00_DeployHook.s.sol`; `PYTH` override in the deploy scripts.
- Live evidence harness `script/trail.py`, analysis `script/latency.py`, and everything in `evidence/`.
- Deployments and transaction trails listed in `README.md`.

## History note

On Dec 3, 2026 the repository's two original local commits were reorganised into topical commits (real
timestamps, nothing backdated). The original two commits are preserved on the local branch
`backup-before-split`. Commits titled "Import existing ..." contain code that predates the event per the author;
their dates are import dates, not authorship dates.

## Organizer approval

The author reports written organizer approval to enter a pre-existing project. The evidence is **not**
included here; add it (with permission) before submitting.

## Open items before submission (need the rights holder)

- [ ] Original-author consent to publish.
- [ ] Choose and add a LICENSE.
- [ ] Attach organizer-approval evidence.
- [ ] Record the demo video (script: `docs/DEMO_SCRIPT.md`).
