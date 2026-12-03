#!/usr/bin/env bash
# Verify the deployed contracts on Sourcify (which also propagates to Uniscan/Blockscout for Unichain Sepolia).
# Reads addresses from .env (USDC, PYTH, HOOK_ADDRESS, CALLBACK_ADDRESS, REACTIVE_ADDRESS). Needs `forge` and `cast`.
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; . ./.env; set +a
SOLC="0.8.37+commit.f401782d"   # from out/*.json metadata of this build
V=(--verifier sourcify --compiler-version "$SOLC" --num-of-optimizations 800 --evm-version cancun --watch)
PM=0x00B036B58a818B1BC34d502D3fE730Db729e62AC            # Uniswap v4 PoolManager, Unichain Sepolia
PROXY=0x775c9B990ADe401060B78D0e98684eEf8d2466C1         # Reactive callback proxy, Unichain Sepolia
FEED=0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace
OWNER=$(cast wallet address --private-key "$PRIVATE_KEY")

forge verify-contract "$USDC" test/mocks/MockERC20.sol:MockERC20 --chain-id 1301 "${V[@]}" \
  --constructor-args "$(cast abi-encode 'constructor(string,string,uint8)' 'Demo USDC (PerpHinge)' dUSDC 6)"
forge verify-contract "$PYTH" src/demo/DemoPriceFeed.sol:DemoPriceFeed --chain-id 1301 "${V[@]}"
forge verify-contract "$HOOK_ADDRESS" src/PerpHingeHook.sol:PerpHingeHook --chain-id 1301 "${V[@]}" \
  --constructor-args "$(cast abi-encode 'constructor(address,address,address,address)' "$PM" "$PYTH" 0x0000000000000000000000000000000000000000 "$OWNER")"
forge verify-contract "$CALLBACK_ADDRESS" src/PerpHingeCallback.sol:PerpHingeCallback --chain-id 1301 "${V[@]}" \
  --constructor-args "$(cast abi-encode 'constructor(address,address,address)' "$PROXY" "$REACTIVE_ADDRESS" "$HOOK_ADDRESS")"
forge verify-contract "$REACTIVE_ADDRESS" src/PerpHingeReactive.sol:PerpHingeReactive --chain-id 5318007 "${V[@]}" \
  --constructor-args "$(cast abi-encode 'constructor(address,address,bytes32,int32)' "$HOOK_ADDRESS" "$PYTH" "$FEED" -8)"
