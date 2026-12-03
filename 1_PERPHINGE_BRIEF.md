# Claude Code Execution Brief: PerpHinge Buildathon Submission

## Mission

Prepare PerpHinge for the **Every Second Counts** track of the Reactive Omni
Buildathon. The entry must demonstrate a real, reproducible loop:

```text
price/position event on Unichain Sepolia or Base Sepolia
  -> Reactive Omni transaction on Lasna
  -> authenticated callback on the origin chain
  -> on-chain liquidation check and result
```

The project is a leveraged-perpetual prototype. Frame the benefit as reducing
the time an unhealthy position remains exposed to further losses; do not claim
that this guarantees prevention of bad debt. A working transaction trail and
measured end-to-end latency matter more than extra product features.

## Rules for Claude Code

1. Read the relevant source, tests, scripts, dependency pins, and current docs
   before changing them. Check the actual working-tree state first.
2. Do not overwrite or revert user changes. Do not rewrite history, initialize
   a new Git repository, squash commits, or commit changes unless explicitly
   asked. If Git metadata is unavailable, state that and do not infer history.
3. Before editing Solidity, verify the deployed-network interfaces against the
   pinned Omni `reactive-lib` source and the current official docs. Never
   substitute guessed APIs or an old legacy example.
4. Work in small, coherent packages. After each package, run the narrowest
   relevant tests/build and report exact outcomes. Do not mark an unrun test as
   passing.
5. Never fabricate deployment addresses, transaction hashes, consent, test
   results, latency values, or organizer approval. Keep secrets in ignored
   environment files; never print or commit private keys.
6. Ask the human before any action that requires funded keys, RPC credentials,
   rights/consent, a license choice, or an organizer eligibility decision.
7. Prefer a smaller, reliable end-to-end demo over broad unfinished features.
   Do not begin optional frontend work until the execution gate is proven.

## Submission fit and non-code gates

This project appears to predate the buildathon. The rules permit prior work as
a dependency, not necessarily as the submission itself. **Resolve this before
representing PerpHinge as eligible.**

- Ask the organizers in writing whether this existing project may be entered,
  and what new work/evidence they require. Record the response in `docs/` only
  with the human's approval.
- Preserve the original history if it is available. Identify which code is
  pre-event and which commits were created during the event; never relabel old
  work as new.
- Confirm rights and obtain any required original-author consent before
  publishing or submitting. The current repository has no `LICENSE`; ask the
  human/rights holder to choose and add one. Do not assume MIT permission from
  an SPDX header.
- Once approved, add a concise provenance/notice document and a build log that
  clearly separates existing work from buildathon work.
- If organizers do not approve the project as an entry, stop submission work
  and report the decision; do not attempt to evade the rule by rebranding or
  rewriting history.

## Baseline and environment gate

Before implementation:

1. Inspect the repository, Git status/history, `.gitmodules`, `foundry.lock`,
   `foundry.toml`, `remappings.txt`, and relevant source and scripts.
2. Run `forge build` and `forge test`; record failures as well as successes.
3. If dependency directories are missing, determine the supported restoration
   path from the repository metadata. Do not silently change dependency
   versions. Pin any Omni library to a reviewed immutable revision and document
   required compiler changes before applying them.
4. Do not change protocol/deployment configuration merely to make a local
   build pass.

The existing brief/repository has used the legacy `reactive-lib` interface.
Omni is a different interface and the old library pin must not be assumed
compatible. Confirm all imports, compiler pragmas, subscription APIs, and
callback APIs in the exact dependency revision used by the build.

## Current implementation state (verified December 1, 2026)

The local source has now been ported to the Omni APIs:

- `src/PerpHingeReactive.sol` subscribes to hook position events and the
  ETH/USD Pyth `PriceFeedUpdate` event, estimates liquidation thresholds,
  applies a 0.5% early-trigger buffer, and requests authenticated callbacks.
- Position scans are bounded and use a rotating cursor; callbacks are limited
  to five per price update. Callback results clear failed pending state.
- `src/PerpHingeCallback.sol` authenticates both the proxy and injected RSC
  address. `src/PerpHingeHook.sol` rejects stale Pyth data in `autoLiquidate`.
- Foundry dependency metadata points at Omni library commit
  `3ade0dcf1d27e67e5783ef807e73a1b9e0c0cce8`; the ETH/USD Pyth event signature
  and Unichain Sepolia callback proxy were verified from upstream sources.
- Local verification passed: `forge build`; `forge test` (52 passed).
- The human reports written organizer approval. Preserve the approval evidence
  with permission. Original-author rights/license confirmation remains pending,
  and funded testnet accounts/RPCs are not ready.
- The deploy scripts now reject the wrong chain: hook/callback phases require
  Unichain Sepolia (1301), and RSC/configure phases require Lasna (5318007).

This is **source/test progress only**, not a working deployed submission. The
current workspace has no root `.git` metadata, so its original history,
provenance, clean diff, and submodule gitlinks cannot be verified or preserved
here. The human asked to continue without Git metadata; do not make commits or
claims about which work predates the event from this workspace.

### Next actions

1. Obtain original-author publication consent and the approved license.
2. When funded testnet accounts and RPCs are ready, deploy the hook, RSC, and
   callback in the order documented in the README and verify one full loop.
3. If any stage fails, fix and re-test it before expanding the demo.
4. Only after a real loop works, add reproducible latency collection, raw
   evidence, multiple trails, and the short demo video.

## Verified Omni requirements

Use the official Reactive docs and the pinned Omni library source as the
authority. Relevant starting references:

- https://dev.reactive.network/
- https://dev.reactive.network/reactive-contracts
- https://dev.reactive.network/callback-contracts
- https://dev.reactive.network/economy
- https://github.com/Reactive-Network/reactive-lib-omni

The docs currently describe the following Omni model; verify it against the
dependency revision before relying on it:

- An RSC inherits `AbstractReactive`, calls `SYSTEM.subscribe(...)`, and
  implements `react(IReactive.LogRecord memory) external onlySystem`.
- The system contract is `0x8888888888888888888888888888888888888888`.
  Omni uses ordinary EVM transactions; remove legacy `vm`, `vmOnly`,
  `service.subscribe`, and emitted `Callback` flows.
- Request callbacks using the versioned system callback configuration. Verify
  the exact `ISystemContract` struct/function names from the pinned library.
- A destination callback must authenticate **both** the callback proxy caller
  and the injected reactive-sender address. The proxy replaces the first
  address argument in the callback payload with the requesting RSC address.
  Use the Omni callback base/modifiers; do not carry over `rvmIdOnly`.
- The callback recipient pays callback fees in the destination chain's native
  token. The RSC pays for Reactive execution in REACT. Failed callbacks are
  charged, so only request callbacks when the price trigger warrants them.
- Callback deployment order is RSC, callback configured with proxy and RSC
  address, then set the callback recipient in the RSC. Verify proxy addresses
  for the selected destination chain from current official sources.

## P0: Prove the loop first

### 1. Restore and validate the local toolchain

- Restore only the dependencies required by the existing lock/submodule
  metadata; pin and document any replacement required for Omni.
- Build and run the existing tests. Preserve the baseline output.
- Do not proceed to deployment if the local build is not reproducible.

### 2. Port the reactive and callback contracts

Files to inspect/change include `src/PerpHingeReactive.sol`,
`src/PerpHingeCallback.sol`, `script/01_DeployReactive.s.sol`, dependency
metadata, and focused tests.

- Replace all legacy RSC and callback APIs with the verified Omni interfaces.
- Keep origin chain ID, hook address, topic signatures, callback chain ID,
  recipient, payload, and gas limit explicit and testable.
- Store callback configuration in a way that avoids the RSC/callback deployment
  address cycle; restrict changes to the owner and test access control.
- Callback must pass the injected sender address in the exact expected first
  argument and enforce proxy plus sender authentication.
- Test authorized/unauthorized reactive execution, callback sender, proxy,
  callback success, callback failure, and owner-only configuration.
- Surface failures meaningfully. Do not swallow low-level-call failures without
  recording useful failure information.

## Deployment operator runbook (Unichain Sepolia + Lasna)

This section is the concrete handoff for Claude Code and the human operator.
The current deployment account/RPC setup is **not ready**. Never deploy until
the human confirms funded accounts and RPC connectivity. Do not ask for or
print secret values in chat.

### `.env` contents

Create/edit the ignored repository-root `.env` locally. Keep real credentials
out of source control and logs. A minimal configuration is:

```dotenv
# Same deployer key is used by Foundry on both chains. Must be funded with
# Unichain Sepolia ETH and Lasna native gas token.
PRIVATE_KEY=0x<funded-testnet-private-key>

# Public endpoints are defaults; use private provider URLs locally if needed.
UNICHAIN_SEPOLIA_RPC=https://sepolia.unichain.org
LASNA_RPC=https://lasna-rpc.rnk.dev/

# Must be a real, compatible ERC-20 deployed on Unichain Sepolia.
# Do not put an unresolved placeholder or a legacy address here.
USDC=0x<verified-unichain-sepolia-usdc-address>

# Existing Unichain Sepolia WETH deployment expected by the scripts.
WETH=0x4200000000000000000000000000000000000006

# These are populated after each deployment and reused in later phases.
HOOK_ADDRESS=0x<new-hook-address>
REACTIVE_ADDRESS=0x<new-lasna-rsc-address>
CALLBACK_ADDRESS=0x<new-unichain-callback-address>
```

`PRIVATE_KEY` must be a Foundry-compatible `0x`-prefixed private key; it must
belong to an account funded on **both** chains. Never use a mainnet-funded
wallet just because it has the same address. RPC URLs must be reachable and
return chain IDs 1301 and 5318007 respectively. The `USDC` address is required
by `00_DeployHook.s.sol`, which enables its pool during hook deployment. Before
broadcasting, verify the token contract and decimals (6 expected). If there is
no suitable existing token, Claude Code must adjust the deployment flow to
deploy/use the demo test token safely; do not guess an address.

Foundry loads `.env` from the project root. Do not commit `.env`. Use the
named RPC aliases below so `foundry.toml` selects the intended endpoint.
Override `DEPLOY_PHASE` per command instead of storing an active phase in `.env`.

### Verify the RPCs before broadcasting

From the repository root, with `.env` present:

```sh
cast chain-id --rpc-url https://sepolia.unichain.org
cast chain-id --rpc-url https://lasna-rpc.rnk.dev/
```

Expected decimal chain IDs are `1301` and `5318007`. Stop if either differs.
To run shell commands that use variables from `.env`, load it locally in the
current shell first (do not print it):

```sh
set -a
. ./.env
set +a
```

Then check the deployer's balances on both networks before any broadcast:

```sh
DEPLOYER_ADDRESS=$(cast wallet address --private-key "$PRIVATE_KEY")
cast balance "$DEPLOYER_ADDRESS" --rpc-url "$UNICHAIN_SEPOLIA_RPC"
cast balance "$DEPLOYER_ADDRESS" --rpc-url "$LASNA_RPC"
```

Do not proceed just because dry-run simulation works.

### Exact deployment phases

Run commands from the repository root. Set/record each returned address in the
ignored `.env` before the next phase. Do not replace one phase's RPC with the
other chain's endpoint.

1. **Deploy hook on Unichain Sepolia**. Initially omit `REACTIVE_CALLBACK`;
   `00_DeployHook.s.sol` uses zero when it is unset. `USDC` and `WETH` must
   already be valid token contracts. Hook deployment also enables its pool.

   ```sh
   forge script script/00_DeployHook.s.sol \
     --rpc-url unichain_sepolia --broadcast
   ```

   Record the printed hook address as `HOOK_ADDRESS`. Verify its code, owner,
   pool manager, Pyth address, and pool configuration on chain.

2. **Deploy RSC on Lasna**. Subscribe arguments bind it to the new hook address
   and configured Pyth/feed.

   ```sh
   DEPLOY_PHASE=reactive \
   forge script script/01_DeployReactive.s.sol \
     --rpc-url lasna --broadcast
   ```

   Record the printed address as `REACTIVE_ADDRESS`. Verify code, constructor
   values, subscriptions, and system-contract execution funding.

3. **Deploy callback on Unichain Sepolia**, configured immutably with the RSC
   sender, callback proxy, and hook.

   ```sh
   DEPLOY_PHASE=callback \
   forge script script/01_DeployReactive.s.sol \
     --rpc-url unichain_sepolia --broadcast
   ```

   Record the printed address as `CALLBACK_ADDRESS`. Verify the callback's
   `_CALLBACK_SENDER`, `_SERVICE_PROVIDER` (proxy), and hook address. Fund the
   callback contract through the Unichain callback proxy in Unichain Sepolia's
   native token.

4. **Configure callback recipient on Lasna**. This registers the callback
   result-event subscription too.

   ```sh
   DEPLOY_PHASE=configure \
   forge script script/01_DeployReactive.s.sol \
     --rpc-url lasna --broadcast
   ```

5. **Authorize callback on Unichain Sepolia hook**.

   ```sh
   DEPLOY_PHASE=configure-hook \
   forge script script/01_DeployReactive.s.sol \
     --rpc-url unichain_sepolia --broadcast
   ```

6. **Fund the RSC on Lasna** with REACT using the current official Omni
   instructions and system contract's `depositTo(address)` for the RSC. Fund
   the callback via the destination callback proxy's `depositTo(address)` in
   Unichain Sepolia's native gas token. Do not send funds to the wrong service
   contract or assume these two balances are interchangeable.

`script/01_DeployReactive.s.sol` reads `HOOK_ADDRESS` for every phase and, as
applicable, `REACTIVE_ADDRESS`/`CALLBACK_ADDRESS`; all phases read `PRIVATE_KEY`
and `DEPLOY_PHASE`. `00_DeployHook.s.sol` reads `PRIVATE_KEY`, `USDC`, and
`WETH`, and accepts optional `REACTIVE_CALLBACK`. The phase scripts enforce
the expected chain IDs. If a transaction fails, stop, inspect the revert and
network state, and fix the root cause before retrying.

### After deploy: prove, don't assume

- Read deployed code and constructor/config values back from both chains.
- Confirm Reactive source events are delivered to `react()`; a successful
  subscription transaction alone does not prove event delivery.
- Trigger a genuine Pyth update containing the configured feed on Unichain
  Sepolia; confirm the RSC transaction and whether it requests a callback.
- Confirm the callback proxy injects the expected RSC address, callback
  authentication passes, and the hook records either successful liquidation
  or a meaningful failed-attempt event.
- Save real tx hashes and timestamps. Do not create a deployment manifest or
  claim end-to-end execution until every stage has been verified.
- Do not deploy the old legacy RSC/callback or use legacy RVM addresses.

### 3. Replace cron polling with a price-triggered event path

Do not use a periodic cron as the liquidation trigger. First compare:

- A hook-emitted price event, updated from swaps and a permissionless price
  update/poke path; or
- A verified Pyth price-update event on the selected origin chain.

Choose one source only after verifying its exact event signature, freshness
semantics, and the relationship between the observed price and the hook's
liquidation check. Document the choice and its limitations.

The RSC should track each open position from `PositionOpened`, update or remove
tracking on close/liquidation events, and request a callback only when the
observed price crosses that position's computed threshold. Bound work per
reactive transaction and make iteration fair (for example, a tested rotating
cursor); do not repeatedly inspect the first few entries or starve later ones.
Prove behavior with at least eight positions, including positions beyond the
first callback batch.

The hook remains the authority: `autoLiquidate` must re-check the live price,
funding-adjusted health, and open-position state before mutating funds. A stale
or false-positive trigger must not be able to liquidate a healthy position.
Measure/consider callback costs when choosing any safety buffer.

### 4. Correct and test liquidation threshold math

`PerpMath` uses 5% maintenance margin. With notional `N`, leverage `L`,
initial margin `N/L`, and no funding, the adverse price move to maintenance is
approximately:

```text
adverseFraction = 1/L - 0.05
long threshold  = entryPrice * (1 - adverseFraction)
short threshold = entryPrice * (1 + adverseFraction)
```

For example, 10x is about a 5% adverse move, 5x about 15%, 2x about 45%, and
1x about 95% (not 9.5% at 10x). This is only an initial threshold: funding,
integer rounding, the hook's exact price source, and implementation details
can shift actual liquidatability. Derive tests against the actual hook math;
never claim the threshold exactly predicts liquidation if it does not.

Tests must cover long/short, supported leverage values, just above/below
threshold, closed positions, funding effects where practical, and callback
re-check rejection when a position is still healthy. Fuzz the threshold
calculation against the same maintenance-margin predicate used by the hook.

## P1: Measured demo and trustworthy latency evidence

Only after the live event-to-callback loop works:

- Deploy a clearly labelled, controllable demo price feed if live Pyth prices
  cannot reliably trigger a demo. Keep production/oracle and demo behavior
  clearly separated in contracts, scripts, and README.
- Add a reproducible harness and preserve raw observations as CSV. Use at
  least 20 measurements if feasible; report sample size and failed attempts.
- Record origin event, Reactive `react` transaction, and callback transaction
  hashes plus chain IDs and block numbers.
- Report block timestamps and locally observed wall-clock durations separately.
  Block timestamps are coarse and clocks/RPCs can be skewed; do not present
  timestamp deltas as sub-second precision. State exactly how each metric was
  measured and its limitations.
- Report at minimum origin-to-reactive, reactive-to-callback, and full-loop
  latency as min/p50/p95/max, with the data or script needed to reproduce it.
- Compare against a slower system only if measured. Otherwise label it a model
  and disclose its assumptions.
- Explain the practical tradeoff: a slow liquidation trigger leaves a
  deteriorating position exposed longer; faster detection does not guarantee
  successful callback delivery, liquidity, or zero bad debt.

## P1: Deployment, funding, and evidence

Use Lasna for the Omni RSC and Unichain Sepolia or Base Sepolia for origin and
callback. Before any broadcast, ask the human for funded testnet accounts and
RPC URLs; never request or expose a private key in chat.

- Deploy in the correct address-dependent order and verify each contract,
  constructor argument, chain ID, and callback proxy.
- Fund the RSC's Reactive execution and the callback contract's destination
  native-token reserve. Document how to inspect debt/reserves and top up.
- Produce at least three genuine end-to-end trails, if the network permits.
  For each, save origin, Reactive, and callback tx hashes and timestamps.
- Add a machine-readable deployment manifest only with verified addresses.
  Never copy legacy RVM addresses into Omni deployment records.
- If an origin-chain indexer/subscription or callback fails, stop and diagnose
  it; do not replace the missing stage with a mock or fabricated evidence.

## P2: Submission polish

After P0/P1 are complete:

- Rewrite the README around the user's problem, the loop, network architecture,
  verified deployments, live transaction trails, measured latency, limitations,
  and reproducible setup.
- Remove stale legacy claims (including cron/RVM activity, 200ms Unichain
  Flashblocks, unmeasured latency, and unsupported oracle-accuracy claims).
- Provide a demo script under three minutes and a video checklist.
- Update the frontend only if it can show verified standard EVM/Reactscan data;
  remove legacy RNK RPC methods rather than disguising them.

## Definition of submission-ready

Mark each item complete only with evidence:

- [ ] Organizer eligibility ruling and provenance/rights/license requirements
      resolved.
- [ ] Clean reproducible build and full tests on the pinned dependencies.
- [ ] Omni RSC and callback use verified Omni interfaces and have focused tests.
- [ ] At least one real origin event -> Reactive transaction -> callback trail.
- [ ] No cron polling; event-triggered detection is tested, fair, and bounded.
- [ ] Hook authority re-checks health; no healthy position is liquidated.
- [ ] Verified deployments and sufficient funding on both Reactive and callback
      sides.
- [ ] At least three real trails, if available, and at least 20 measured latency
      samples or a clear explanation why the smaller sample is all that exists.
- [ ] README/demo instructions match deployed code and measured evidence.
- [ ] Public repository and open-source license/attribution are approved.

If any external gate remains blocked, report the exact blocker and leave the
submission marked **not ready**. The buildathon dates in the supplied brief are
November 5 to December 5, 2026; check the official submission page for the
current deadline and requirements before claiming submission status.

## Human-provided inputs required

- Organizer's written ruling on use of this pre-existing project.
- Original-author rights/consent and the approved license.
- Funded Unichain Sepolia/Base Sepolia and Lasna accounts and RPC URLs.
- Approval to publish deployment addresses, transaction trails, and provenance
  records.
- Human-recorded demo video and permission to publish it.
