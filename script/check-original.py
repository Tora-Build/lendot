#!/usr/bin/env python3
"""Proves that the deployed contracts have the same code as the originals of Morpho. Reads only. No keys, no build.

Usage: python3 script/check-original.py [chain id]      Default: 505
Optional: RPC_URL, ETH_RPC_URL, BASE_RPC_URL, RECORD (another deployments file)

It reads the code from both chains. The code may differ only where the compiler stores a value that is set at
deployment, such as the address of Morpho in the interest model. Each of these values is printed.
"""
import json, os, pathlib, sys, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
chain_id = sys.argv[1] if len(sys.argv) > 1 else "505"
config = json.loads((ROOT / f"config/{chain_id}.json").read_text())
path = pathlib.Path(os.environ.get("RECORD") or ROOT / f"deployments/{chain_id}.json")
if not path.exists():
    sys.exit(f"No {path}. Nothing is deployed on chain {chain_id} yet.")
record = json.loads(path.read_text())
HERE = os.environ.get("RPC_URL") or config["chain"]["rpcUrl"]
ETHEREUM = os.environ.get("ETH_RPC_URL") or "https://ethereum-rpc.publicnode.com"
BASE = os.environ.get("BASE_RPC_URL") or "https://mainnet.base.org"

# Name, key in the record, original, its chain, and the places (start, length) of the values set at deployment.
CONTRACTS = [
    ("Morpho Blue", "morpho", "0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb", ETHEREUM, [(6282, 32), (9401, 32)]),
    ("AdaptiveCurveIrm", "adaptiveCurveIrm", "0x870aC11D48B15DB9a138Cf899d20F13F79Ba00BC", ETHEREUM, [(137, 32), (359, 32)]),
    ("Bundler3", "bundler3", "0x6566194141eefa99Af43Bb5Aa71460Ca2Dc90245", ETHEREUM, []),
    ("GeneralAdapter1", "generalAdapter1", "0xb98c948CFA24072e58935BC004a8A7b376AE746A", BASE, [(383, 32), (809, 32), (903, 32), (1245, 32), (1321, 32), (1944, 32), (2119, 32), (2499, 32), (3138, 32), (3246, 32), (3502, 32), (3664, 32), (4391, 32), (4469, 32), (4640, 32), (5007, 32), (5206, 32), (5812, 32), (6523, 32), (6673, 32), (6847, 32), (7342, 32), (7557, 32), (7712, 32), (8164, 32), (8242, 32), (8724, 32), (9196, 32), (9303, 32), (9564, 32), (9671, 32), (10071, 32), (10325, 32), (10479, 32), (12260, 32)]),
]


def rpc(url, method, *params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    headers = {"content-type": "application/json", "user-agent": "check-original"}
    with urllib.request.urlopen(urllib.request.Request(url, body, headers), timeout=30) as answer:
        reply = json.load(answer)
    if "result" not in reply:
        sys.exit(f"{url}: {reply.get('error')}")
    return reply["result"]


if int(rpc(HERE, "eth_chainId"), 16) != int(chain_id):
    sys.exit(f"{HERE} is not chain {chain_id}")
bad = 0
for name, key, original, where, places in CONTRACTS:
    address = record.get(key)
    if not address or int(address, 16) == 0:
        print(f"-     {name}: not deployed")
        continue
    ours, theirs = (bytearray.fromhex(rpc(url, "eth_getCode", a, "latest")[2:]) for url, a in ((HERE, address), (where, original)))
    values = sorted({ours[s : s + n].hex().lstrip("0") for s, n in places}) if len(ours) == len(theirs) else []
    for s, n in places:
        ours[s : s + n] = theirs[s : s + n] = bytes(n)
    same = len(ours) > 0 and ours == theirs
    bad += not same
    print(f"{'SAME ' if same else 'DIFF '} {name}: {address} = {original}, {len(ours)} bytes")
    for value in values:
        print(f"        set at deployment: 0x{value}")
print("All Morpho contracts have the original code." if not bad else f"{bad} contract(s) are NOT the original code.")
print("Not from Morpho: the Euler oracle (see README), and the new price adapters and Liquidator (no outside audit).")
sys.exit(bool(bad))
