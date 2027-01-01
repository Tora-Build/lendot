#!/usr/bin/env python3
"""Shows the original source of Morpho on the explorer. No keys and no transactions.

Usage: python3 script/verify-source.py [chain id] [--send]      Default: 505

Without --send it only gets the source files from Sourcify, which checked them against the originals, and prints
what it would do. With --send it gives them to the explorer of config/<chain id>.json, which must be a Blockscout. The
explorer compiles them and compares the result with the code on the chain.
Optional: RECORD (another deployments file), SAVE (a folder for the source files)
"""
import json, os, pathlib, sys, urllib.request, uuid

ROOT = pathlib.Path(__file__).resolve().parent.parent
args = [a for a in sys.argv[1:] if a != "--send"]
chain_id = args[0] if args else "505"
explorer = json.loads((ROOT / f"config/{chain_id}.json").read_text())["chain"]["explorer"]["url"].rstrip("/")
path = pathlib.Path(os.environ.get("RECORD") or ROOT / f"deployments/{chain_id}.json")
record = json.loads(path.read_text()) if path.exists() else {}
AGENT = {"user-agent": "verify-source"}

# Key in the record, original, its chain
CONTRACTS = [
    ("morpho", "0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb", 1),
    ("adaptiveCurveIrm", "0x870aC11D48B15DB9a138Cf899d20F13F79Ba00BC", 1),
    ("bundler3", "0x6566194141eefa99Af43Bb5Aa71460Ca2Dc90245", 1),
    ("generalAdapter1", "0xb98c948CFA24072e58935BC004a8A7b376AE746A", 8453),
]


def get(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=60) as answer:
        return json.load(answer)


def send(address, name, compiler, source):
    """The form of Blockscout for a standard JSON input."""
    line = uuid.uuid4().hex
    fields = {"compiler_version": f"v{compiler}", "contract_name": name, "autodetect_constructor_args": "true", "license_type": "gnu_gpl_v2"}
    body = "".join(f'--{line}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n' for k, v in fields.items())
    body += f'--{line}\r\nContent-Disposition: form-data; name="files[0]"; filename="input.json"\r\nContent-Type: application/json\r\n\r\n{source}\r\n--{line}--\r\n'
    url = f"{explorer}/api/v2/smart-contracts/{address}/verification/via/standard-input"
    request = urllib.request.Request(url, body.encode(), {**AGENT, "content-type": f"multipart/form-data; boundary={line}"})
    with urllib.request.urlopen(request, timeout=120) as answer:
        return answer.read().decode()


for key, original, chain in CONTRACTS:
    found = get(f"https://sourcify.dev/server/v2/contract/{chain}/{original}?fields=stdJsonInput,compilation,runtimeMatch")
    # Bundler3 and GeneralAdapter1 have no metadata hash, so Sourcify says "match" in place of "exact_match".
    if found["runtimeMatch"] not in ("exact_match", "match"):
        sys.exit(f"{key}: Sourcify does not confirm the source of {original}")
    name, compiler = found["compilation"]["fullyQualifiedName"], found["compilation"]["compilerVersion"]
    source = json.dumps(found["stdJsonInput"])
    if os.environ.get("SAVE"):
        (pathlib.Path(os.environ["SAVE"]) / f"{key}.json").write_text(json.dumps(found))
    address = record.get(key)
    print(f"{key}: {name}, solc {compiler}, {len(found['stdJsonInput']['sources'])} files -> {address or 'not deployed'}")
    if "--send" in sys.argv and address:
        print("   ", send(address, name, compiler, source))
