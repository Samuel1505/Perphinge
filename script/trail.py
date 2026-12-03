#!/usr/bin/env python3
"""Run N real end-to-end liquidation trails on Unichain Sepolia + Lasna and record raw evidence.

Per trail: set demo price -> open 5x long -> wait for RSC to track it -> drop demo price (origin tx)
-> find the Lasna react tx and the Unichain callback tx. Nothing is mocked; every hash is read from chain.
Usage: python3 script/trail.py N [out.csv]      (reads .env from repo root; needs `cast` on PATH)
Timestamps: block timestamps are integer seconds; wall_* columns are local clock and include RPC latency.
"""
import csv, json, os, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
U = os.environ.get("UNICHAIN_SEPOLIA_RPC", "https://sepolia.unichain.org")
L = os.environ.get("LASNA_RPC", "https://lasna-rpc.rnk.dev/")
FEED_ID = "0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace"
HIGH, LOW = 3000, 2500  # demo ETH/USD: entry price and the crossing price (5x long liquidates ~2550)
MARGIN = 100_000_000  # 100 dUSDC (6 decimals)


def load_env():
    env = {}
    for line in open(os.path.join(ROOT, ".env")):
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            env[k] = v
    return env


E = load_env()
PK = E["PRIVATE_KEY"]


def cast(*args, check=True):
    """Run cast. Read-only commands are retried (public RPCs are flaky); `send` is never retried here."""
    attempts = 1 if args[0] == "send" else 4
    for n in range(attempts):
        r = subprocess.run(["cast", *args], capture_output=True, text=True)
        if r.returncode == 0 or not check:
            return r.stdout.strip()
        err = (r.stderr + r.stdout).replace(PK, "<pk>").strip()
        if n < attempts - 1:
            time.sleep(1 + n)
    raise RuntimeError("cast %s failed: %s" % (args[0], err[:300]))


_NONCE = {}  # local nonce per RPC: load-balanced public RPCs can return a stale nonce right after a tx


def send(rpc, to, sig, *args):
    addr = cast("wallet", "address", "--private-key", PK)
    chain_nonce = int(cast("nonce", addr, "--rpc-url", rpc))
    nonce = max(chain_nonce, _NONCE.get(rpc, 0))
    try:
        out = cast("send", to, sig, *args, "--private-key", PK, "--rpc-url", rpc, "--nonce", str(nonce), "--json")
    except Exception:
        _NONCE.pop(rpc, None)  # re-sync from chain on the next send
        raise
    _NONCE[rpc] = nonce + 1
    d = json.loads(out)
    if d["status"] not in ("0x1", 1, "1"):
        raise RuntimeError("tx failed: " + d["transactionHash"])
    return d["transactionHash"], int(d["blockNumber"], 16)


def block_ts(rpc, num):
    return int(cast("block", str(num), "--rpc-url", rpc, "-f", "timestamp"))


def block_num(rpc):
    return int(cast("block-number", "--rpc-url", rpc))


def logs(rpc, addr, frm, topic=None):
    args = ["logs", "--address", addr, "--from-block", str(frm), "--to-block", "latest", "--rpc-url", rpc, "--json"]
    if topic:
        args.insert(1, topic)
    return json.loads(cast(*args) or "[]")


def tracked_count():
    return int(cast("call", E["REACTIVE_ADDRESS"], "activePositionCount()(uint256)", "--rpc-url", L).split()[0])


def set_price(usd):
    return send(U, E["PYTH"], "setPrice(bytes32,int64,int32)", FEED_ID, str(usd * 10**8), "-8")


def pool_key():
    a, b = E["WETH"], E["USDC"]
    c0, c1 = (a, b) if int(a, 16) < int(b, 16) else (b, a)
    return "(%s,%s,3000,60,%s)" % (c0, c1, E["HOOK_ADDRESS"])


def wait(pred, timeout, what):
    t = time.time()
    while time.time() - t < timeout:
        v = pred()
        if v:
            return v
        time.sleep(0.5)
    raise TimeoutError("timed out waiting for " + what)


def one_trail(i):
    row = {"trail": i}
    set_price(HIGH)
    base = tracked_count()
    send(U, E["USDC"], "approve(address,uint256)", E["HOOK_ADDRESS"], str(MARGIN))
    open_tx, open_blk = send(U, E["HOOK_ADDRESS"], "openPosition((address,address,uint24,int24,address),bool,uint256,uint8,bytes[])",
                             pool_key(), "true", str(MARGIN), "5", "[]")
    row.update(open_tx=open_tx, open_block=open_blk)
    wait(lambda: tracked_count() > base, 60, "RSC to track the position")
    lasna_from = block_num(L)

    row["wall_drop_send"] = time.time()
    drop_tx, drop_blk = set_price(LOW)
    row["wall_drop_receipt"] = time.time()
    row.update(origin_tx=drop_tx, origin_block=drop_blk, origin_ts=block_ts(U, drop_blk))

    cb = wait(lambda: [l for l in logs(U, E["CALLBACK_ADDRESS"], drop_blk) if int(l["blockNumber"], 16) >= drop_blk] or None,
              90, "callback tx")[0]
    row["wall_callback_seen"] = time.time()
    cb_blk = int(cb["blockNumber"], 16)
    row.update(callback_tx=cb["transactionHash"], callback_block=cb_blk, callback_ts=block_ts(U, cb_blk),
               callback_success=int(cb["data"][2:66], 16))

    # Lasna react tx: the RSC's PriceUpdateProcessed event whose publishTime equals the drop block timestamp
    def find_react():
        for l in logs(L, E["REACTIVE_ADDRESS"], lasna_from):
            if int(l["topics"][1], 16) == row["origin_ts"]:
                return l
    r = wait(find_react, 90, "Lasna react tx")
    r_blk = int(r["blockNumber"], 16)
    row.update(react_tx=r["transactionHash"], react_block=r_blk, react_ts=block_ts(L, r_blk))
    # liquidation precondition for the next trail: RSC must have dropped the position
    wait(lambda: tracked_count() <= base, 60, "RSC to clear position")
    return row


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "evidence", "trails.csv")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    cols = ["trail", "open_tx", "open_block", "origin_tx", "origin_block", "origin_ts", "react_tx", "react_block",
            "react_ts", "callback_tx", "callback_block", "callback_ts", "callback_success", "wall_drop_send",
            "wall_drop_receipt", "wall_callback_seen", "error"]
    new = not os.path.exists(out)
    with open(out, "a", newline="") as f:
        w = csv.DictWriter(f, cols, extrasaction="ignore")
        if new:
            w.writeheader()
        for i in range(1, n + 1):
            try:
                row = one_trail(i)
                print("trail %d ok: origin %s react %s callback %s" % (i, row["origin_tx"], row["react_tx"], row["callback_tx"]))
            except Exception as e:  # record failures too; do not hide them
                row = {"trail": i, "error": str(e)[:200]}
                print("trail %d FAILED: %s" % (i, e))
            w.writerow(row)
            f.flush()


if __name__ == "__main__":
    main()
