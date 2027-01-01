# Source this file, do not run it: . script/env.sh
# Loads .env, then sets the addresses of one chain for the commands in docs/. It reads files only and sends nothing.
# CHAIN_ID chooses the chain when more than one has a configuration. RPC_URL from .env wins over the configuration.
if [ -f .env ]; then set -a; . ./.env; set +a; fi
export CHAIN_ID="${CHAIN_ID:-505}"
eval "$(python3 - "$CHAIN_ID" <<'PY'
import json, os, shlex, sys
c = json.load(open(f"config/{sys.argv[1]}.json"))
out = {
    "RPC_URL": os.environ.get("RPC_URL") or c["chain"]["rpcUrl"],
    "BASE": c["tokens"]["base"]["address"], "QUOTE": c["tokens"]["quote"]["address"],
    "POOL": c["dex"]["pool"], "POOL_FEE": c["dex"]["poolFee"], "POSITIONS": c["dex"]["positionManager"],
}
record = f"deployments/{sys.argv[1]}.json"
if os.path.exists(record):
    d = json.load(open(record))
    out.update(MORPHO=d["morpho"], LIQUIDATOR=d["liquidator"])
    for name, m in zip("AB", d["markets"]):
        out[f"ID_{name}"], out[f"ORACLE_{name}"] = m["id"], m["oracle"]
        out[f"MARKET_{name}"] = "(" + ",".join(m[k] for k in ("loanToken", "collateralToken", "oracle", "irm", "lltv")) + ")"
for k, v in out.items():
    print(f"export {k}={shlex.quote(str(v))}")
PY
)"
export MARKET_TYPE="(address,address,address,address,uint256)"
