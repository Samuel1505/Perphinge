# Omni integration notes

Source of truth: `lib/reactive-lib` @ `3ade0dcf1d27e67e5783ef807e73a1b9e0c0cce8`
(Reactive-Network/reactive-lib-omni). Items marked **UNVERIFIED** were not
checked against the live docs/network and must be confirmed before deploy.

The brief has no numbered "section 4 research questions", so these cover the
five things the port depends on.

## 1. How does an RSC subscribe and receive events?
- Inherit `AbstractReactive`; `SYSTEM` is the constant
  `0x8888888888888888888888888888888888888888`.
- Subscribe with `SYSTEM.subscribe(chainId, contract, topic0, topic1, topic2, topic3)`;
  wildcard is `REACTIVE_IGNORE` (0xa65f96fc...13ad). `unsubscribe` has the same shape.
- Events arrive via `react(IReactive.LogRecord)` guarded by `onlySystem`.
- No `vm`/`vmOnly`/`service` split: Omni uses ordinary EVM transactions.
  (Verified from `AbstractReactive.sol`.)

## 2. How does an RSC request a callback?
- `SYSTEM.requestCallbackV_1_0(CallbackConfiguration_V_1_0{chainId, recipient, gasLimit, payload})`,
  or the versioned `requestCallback(CallbackVersion.V_1_0, abi.encode(config))`.
- No emitted `Callback` event. Used in `PerpHingeReactive._requestCallback`.

## 3. How does the destination callback authenticate?
- Two checks: `onlyServiceProvider` (msg.sender is the callback proxy) and
  `onlyCallbackSender(addr)` (the injected address equals `_CALLBACK_SENDER`).
- The proxy overwrites the **first `address` argument** of the payload with the
  requesting RSC address, so the payload must start with an address
  (we send `address(0)` as a placeholder). See `PerpHingeCallback.autoLiquidate`.
- `rvmIdOnly` from legacy is gone.

## 4. Who pays for what?
- RSC pays for Reactive execution in REACT; callback contract pays destination
  gas in the destination native token (ETH) via the proxy. Both use
  `depositTo(address)` on their respective service contract (`IPayable`).
- Failed callbacks are still charged. **UNVERIFIED:** exact funding amounts
  and current faucet/instructions - check https://dev.reactive.network/economy.

## 5. Addresses and chain IDs used
- Unichain Sepolia 1301; Lasna 5318007 (both RPCs answered with these IDs).
- On-chain check (Unichain Sepolia): contract code exists at the callback proxy,
  Pyth, PoolManager and WETH addresses below. That proves a contract is there,
  not that it is the right one.
- Callback proxy in `script/01_DeployReactive.s.sol`:
  `0x775c9B990ADe401060B78D0e98684eEf8d2466C1` - **UNVERIFIED against current
  official docs.** Pyth `0x2880aB15...7B43` and ETH/USD feed id likewise should
  be re-confirmed on-chain (`cast code`) before deploy.

## Open risks
- Subscribing to Pyth `PriceFeedUpdate` relies on the live feed updating;
  a labelled demo feed is likely needed to trigger liquidations on demand.
- `docs/` is listed in `.gitignore`; remove that line if these notes should be
  committed.
