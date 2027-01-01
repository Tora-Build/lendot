#!/usr/bin/env bash
# Runs all scripts on a local anvil fork, in the order of a real launch. It sends nothing to the real chain.
# Usage: script/rehearse.sh
# Optional: CHAIN_ID (505), RPC_URL (the RPC of config/<chain id>.json), FORK_BLOCK (a recent block), PORT (8605).
# USE_ENV=true rehearses the real settings: DEPLOYER, OWNER_MULTISIG, OWNER_SIGNERS, FEE_RECIPIENT and
# LIQUIDATOR_RECIPIENT come from the environment. The multisig must be on the chain and must have sent a transaction.
# Without USE_ENV, test addresses are used and the script makes its own Safe.
# SERVE=true keeps the local chain running after the rehearsal, for example for a web app. Its addresses are in
# deployments/local.json. Without SERVE the record has another name, so it cannot replace the one of a running chain.
# P2P=true also deploys Midnight, for fixed-rate loans between two people. It needs the Osaka rules, so the local chain
# uses them. The real chain can still have older rules. Then the P2P contracts cannot work there yet.
set -euo pipefail
cd "$(dirname "$0")/.."

CHAIN_ID=${CHAIN_ID:-505}
CONFIG=config/$CHAIN_ID.json
[ -e "$CONFIG" ] || { echo "There is no $CONFIG"; exit 1; }
# json FILE KEY [DEFAULT]
json() { python3 -c 'import json,sys
v=json.load(open(sys.argv[1]))
try:
    for k in sys.argv[2].split("."): v=v[int(k)] if isinstance(v,list) else v[k]
except KeyError:
    if len(sys.argv) < 4: raise
    v=sys.argv[3]
print(v)' "$@"; }
RPC_URL=${RPC_URL:-$(json "$CONFIG" chain.rpcUrl)}

USE_ENV=${USE_ENV:-}
if [ "$USE_ENV" = true ]; then
  : "${DEPLOYER:?}" "${OWNER_MULTISIG:?}" "${OWNER_SIGNERS:?}" "${LIQUIDATOR_RECIPIENT:?}"
fi
if [ -e "deployments/$CHAIN_ID.json" ]; then
  echo "The real deployment exists (deployments/$CHAIN_ID.json). This rehearsal is only for the time before it."; exit 1
fi

PORT=${PORT:-8605}
LOCAL=http://127.0.0.1:$PORT
WORK=$(mktemp -d)
RECORD=deployments/local.json
[ "${SERVE:-}" = true ] || RECORD=deployments/local-$PORT.json
if [ -e "$RECORD" ]; then
  echo "$RECORD exists. Another rehearsal uses it. If none is running, delete the file."; exit 1
fi
export LOCAL_RECORD=$RECORD
ANVIL=
cleanup() {
  [ -z "$ANVIL" ] || kill "$ANVIL" 2>/dev/null || true
  rm -rf "$WORK" "$RECORD"
}
trap cleanup EXIT INT TERM

if curl -s -o /dev/null "$LOCAL"; then echo "Port $PORT is in use. Set PORT."; ANVIL=; exit 1; fi
anvil --fork-url "$RPC_URL" ${FORK_BLOCK:+--fork-block-number "$FORK_BLOCK"} --port "$PORT" \
  --hardfork "$([ "${P2P:-}" = true ] && echo osaka || echo prague)" --gas-limit 70000000 --auto-impersonate --silent &
ANVIL=$!
for _ in $(seq 60); do cast chain-id --rpc-url "$LOCAL" >/dev/null 2>&1 && break; sleep 0.5; done
[ "$(cast chain-id --rpc-url "$LOCAL")" = "$CHAIN_ID" ] || { echo "The fork is not chain $CHAIN_ID"; exit 1; }

# From here nothing uses the real RPC directly.
export FOUNDRY_BROADCAST="$WORK/broadcast"
BASE=$(json "$CONFIG" tokens.base.address)
QUOTE=$(json "$CONFIG" tokens.quote.address)
POOL=$(json "$CONFIG" dex.pool)
NFT=$(json "$CONFIG" dex.positionManager)
SLOTS=$(json "$CONFIG" oracle.cardinality)
# Accounts that hold enough of a token. Not needed for a token that wraps the native coin.
BASE_HOLDER=$(json "$CONFIG" rehearsal.baseHolder "")
QUOTE_HOLDER=$(json "$CONFIG" rehearsal.quoteHolder "")
send() { cast send --rpc-url "$LOCAL" --unlocked --from "$@" >/dev/null; }
rpc() { cast rpc --rpc-url "$LOCAL" "$@" >/dev/null; }
whole() { python3 -c 'import sys; print(int(sys.argv[1]) * 10 ** int(sys.argv[2]))' "$1" "$(json "$CONFIG" "tokens.$2.decimals")"; }
# give TO base|quote AMOUNT
give() {
  local token=$BASE holder=$BASE_HOLDER
  [ "$2" = base ] || { token=$QUOTE; holder=$QUOTE_HOLDER; }
  if [ "$(json "$CONFIG" "tokens.$2.wrapsNative")" = True ]; then send "$1" "$token" "deposit()" --value "$3"
  else
    [ -n "$holder" ] || { echo "Set rehearsal.$2Holder in $CONFIG"; exit 1; }
    send "$holder" "$token" "transfer(address,uint256)" "$1" "$3"
  fi
}

[ "$USE_ENV" = true ] || export DEPLOYER=0x00000000000000000000000000000000d3b10111
TRADER=0x000000000000000000000000000000007Ade0001
for a in "$DEPLOYER" "$TRADER" $BASE_HOLDER $QUOTE_HOLDER; do rpc anvil_setBalance "$a" 0xd3c21bcecceda1000000; done

# The state of the pool on the real chain: the slots in use and the slots requested.
read -r ACTIVE NEXT < <(cast call "$POOL" "slot0()(uint160,int24,uint16,uint16,uint16,uint8,bool)" --rpc-url "$LOCAL" \
  | python3 -c 'import sys; v=[x.split()[0] for x in sys.stdin.read().splitlines()]; print(v[3], v[4])')
echo "The pool uses $ACTIVE observations, and $NEXT are requested."

# The slots that nobody requested are empty on the real chain. Say so here, so that anvil does not ask the RPC for each
# one. Uniswap V3 stores the list from slot 8. If this pool has another layout, this part is left out.
OLDEST=$(cast call "$POOL" "observations(uint256)(uint32,int56,uint160,bool)" 0 --rpc-url "$LOCAL" | head -1 | cut -d' ' -f1)
python3 - "$LOCAL" "$POOL" "$NEXT" "$SLOTS" "$(cast storage "$POOL" 8 --rpc-url "$LOCAL")" "$OLDEST" <<'PY'
import json, sys, urllib.request
url, pool, first, slots, word, timestamp = sys.argv[1:]
if int(word, 16) % 2**32 != int(timestamp): sys.exit(0)
calls = [{"jsonrpc": "2.0", "id": i, "method": "anvil_setStorageAt", "params": [pool, hex(8 + i), "0x" + "0" * 64]}
         for i in range(int(first), int(slots))]
for n in range(0, len(calls), 400):
    req = urllib.request.Request(url, json.dumps(calls[n:n + 400]).encode(), {"content-type": "application/json"})
    bad = [r for r in json.load(urllib.request.urlopen(req)) if "error" in r]
    if bad: sys.exit(str(bad[0]))
PY

give "$DEPLOYER" quote "$(whole 1 quote)"
[ "$(json "$CONFIG" tokens.base.wrapsNative)" = True ] || give "$DEPLOYER" base "$(whole 1 base)"

# $1 can hold options, so it is not quoted in the forge commands.
# FROM is the sender, normally the deployer.
run() {
  echo "== $1"
  forge script script/$1 --rpc-url "$LOCAL" --broadcast $([ -n "${NO_SLOW:-}" ] || echo --slow) --legacy --start-fresh --unlocked --sender "${FROM:-$DEPLOYER}" >"$WORK/log" 2>&1 ||
    { tail -60 "$WORK/log"; echo "FAILED: $1"; exit 1; }
  sed -n '/== Logs ==/,/^$/p;/ONCHAIN EXECUTION COMPLETE/p;/Total Paid/p' "$WORK/log" | grep -v "== Logs"
}
must_fail() {
  echo "== $1 (must stop: $2)"
  if forge script script/$1 --rpc-url "$LOCAL" --sender "$DEPLOYER" >"$WORK/log" 2>&1; then
    echo "FAILED: it did not stop"; exit 1
  fi
  grep -q "$2" "$WORK/log" || { tail -30 "$WORK/log"; echo "FAILED: another reason"; exit 1; }
}

# One transaction of the multisig: signer 1 accepts it on the chain, signer 2 sends it. On the real chain the signers
# do this in the app of the multisig.
safe() {
  local hash sig nonce zero=0x0000000000000000000000000000000000000000
  nonce=$(cast call "$OWNER_MULTISIG" "nonce()(uint256)" --rpc-url "$LOCAL")
  hash=$(cast call "$OWNER_MULTISIG" "getTransactionHash(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,uint256)(bytes32)" \
    "$1" 0 "$2" 0 0 0 0 $zero $zero "$nonce" --rpc-url "$LOCAL")
  send "$SIGNER_1" "$OWNER_MULTISIG" "approveHash(bytes32)" "$hash"
  # Two signatures of type 1 ("this owner approved the hash" or "this owner is the sender"), in the order of the addresses.
  sig=0x$(for s in $SIGNER_1 $SIGNER_2; do printf '%064s%064d01' "${s#0x}" 0 | tr ' ' 0; done)
  send "$SIGNER_2" "$OWNER_MULTISIG" "execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)" \
    "$1" 0 "$2" 0 0 0 0 $zero $zero "$sig"
}

export DEPLOY_BUNDLER="${DEPLOY_BUNDLER:-}" CONFIRM_RENOUNCE=
if [ "$USE_ENV" != true ]; then
  # A real Safe with 3 signers and 2 signatures, from the Safe contracts on this chain.
  SIGNER_1=0x0000000000000000000000000000000051600001
  SIGNER_2=0x0000000000000000000000000000000051600002
  SIGNER_3=0x0000000000000000000000000000000051600003
  for a in $SIGNER_1 $SIGNER_2; do rpc anvil_setBalance "$a" 0xde0b6b3a7640000; done
  export OWNER_SIGNERS=$SIGNER_1,$SIGNER_2,$SIGNER_3 FEE_RECIPIENT= UNSAFE_OWNER_CONFIRM=
  FACTORY=$(json "$CONFIG" safe.factory)
  CODE=$(json "$CONFIG" safe.singletonL2)
  SETUP=$(cast calldata "setup(address[],uint256,address,bytes,address,address,uint256,address)" "[$OWNER_SIGNERS]" 2 \
    0x0000000000000000000000000000000000000000 0x "$(json "$CONFIG" safe.fallbackHandler)" \
    0x0000000000000000000000000000000000000000 0 0x0000000000000000000000000000000000000000)
  CREATE=("$FACTORY" "createProxyWithNonce(address,bytes,uint256)" "$CODE" "$SETUP" 1)
  export OWNER_MULTISIG=$(cast call "$FACTORY" "createProxyWithNonce(address,bytes,uint256)(address)" "$CODE" "$SETUP" 1 --rpc-url "$LOCAL")
  send "$SIGNER_1" "${CREATE[@]}"
  echo "Multisig $OWNER_MULTISIG, version $(cast call "$OWNER_MULTISIG" "VERSION()(string)" --rpc-url "$LOCAL")"
  export LIQUIDATOR_RECIPIENT=$OWNER_MULTISIG
  safe "$OWNER_MULTISIG" 0x
fi

if [ "$ACTIVE" = 1 ]; then
  [ "$NEXT" -ge "$SLOTS" ] || must_fail Deploy.s.sol "raise the cardinality"
  NO_SLOW=1 run PreparePool.s.sol
  must_fail Deploy.s.sol "must write 1 more"
elif [ "$ACTIVE" -lt "$SLOTS" ]; then
  NO_SLOW=1 run PreparePool.s.sol
  echo "The pool must write many more observations first. See step 2 in docs/deploy.md. This rehearsal stops here."
  exit 1
else
  echo "The pool is already prepared, so the checks for a pool that is not ready are left out."
fi

# One observation: a full-range position through the position manager. Then one TWAP window.
FULL_BASE=$(json "$CONFIG" rehearsal.fullRange.base)
FULL_QUOTE=$(json "$CONFIG" rehearsal.fullRange.quote)
give "$TRADER" base "$FULL_BASE"
give "$TRADER" quote "$FULL_QUOTE"
for t in "$BASE" "$QUOTE"; do send "$TRADER" "$t" "approve(address,uint256)" "$NFT" "$(cast max-uint)"; done
SPACING=$(cast call "$POOL" "tickSpacing()(int24)" --rpc-url "$LOCAL")
TICK=$((887272 / SPACING * SPACING))
PAIR="$BASE,$QUOTE" AMOUNTS="$FULL_BASE,$FULL_QUOTE"
# The pool sorts its tokens by address.
[ "$(cast call "$POOL" "token0()(address)" --rpc-url "$LOCAL")" = "$(cast to-check-sum-address "$BASE")" ] ||
  { PAIR="$QUOTE,$BASE"; AMOUNTS="$FULL_QUOTE,$FULL_BASE"; }
send "$TRADER" "$NFT" \
  "mint((address,address,uint24,int24,int24,uint256,uint256,uint256,uint256,address,uint256))" \
  "($PAIR,$(json "$CONFIG" dex.poolFee),-$TICK,$TICK,$AMOUNTS,0,0,$TRADER,$(cast max-uint))"
# The one old observation can be older than the window. Then the history is long enough at once.
WINDOW=$(json "$CONFIG" oracle.twapWindow)
AGE=$(($(cast block --rpc-url "$LOCAL" -f timestamp) - OLDEST))
if [ "$ACTIVE" = 1 ] && [ "$AGE" -lt $((WINDOW - 60)) ]; then must_fail Deploy.s.sol "too short"; fi
rpc evm_increaseTime "$WINDOW"
rpc evm_mine

run Deploy.s.sol
# Reads the originals from Ethereum and Base. Every byte must be equal.
RECORD=$RECORD RPC_URL=$LOCAL python3 script/check-original.py "$CHAIN_ID"
must_fail HealthCheck.s.sol Unhealthy
must_fail "Configure.s.sol --tc Handover" NotConfigured
run "Configure.s.sol --tc Configure"
must_fail HealthCheck.s.sol Unhealthy
run "Configure.s.sol --tc Handover"
run HealthCheck.s.sol
run DeployLiquidator.s.sol

if [ "$USE_ENV" != true ]; then
  echo "== The multisig changes a fee and removes the change"
  MORPHO=$(json "$RECORD" morpho)
  MARKET=$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1]))["markets"][0]
print("(" + ",".join(m[k] for k in ("loanToken", "collateralToken", "oracle", "irm", "lltv")) + ")")' "$RECORD")
  FEE=$(json "$CONFIG" market.fee)
  for fee in $((FEE / 2)) "$FEE"; do
    safe "$MORPHO" "$(cast calldata "setFee((address,address,address,address,uint256),uint256)" "$MARKET" $fee)"
    [ "$fee" = "$FEE" ] || must_fail HealthCheck.s.sol Unhealthy
  done
  run HealthCheck.s.sol
fi

echo "== Second run of each script"
NONCE=$(cast nonce "$DEPLOYER" --rpc-url "$LOCAL")
NO_SLOW=1 run PreparePool.s.sol
run Deploy.s.sol
run "Configure.s.sol --tc Configure"
run "Configure.s.sol --tc Handover"
run DeployLiquidator.s.sol
[ "$(cast nonce "$DEPLOYER" --rpc-url "$LOCAL")" = "$NONCE" ] || { echo "FAILED: a second run sent a transaction"; exit 1; }
[ "$(json "$RECORD" deployBlock)" -gt 0 ] || { echo "FAILED: no deploy block in the record"; exit 1; }
[ "$(cast code "$(json "$RECORD" liquidator)" --rpc-url "$LOCAL")" != 0x ] || { echo "FAILED: no liquidator in the record"; exit 1; }
[ "$(cast call "$(json "$RECORD" morpho)" "owner()(address)" --rpc-url "$LOCAL")" = "$OWNER_MULTISIG" ] ||
  { echo "FAILED: wrong owner"; exit 1; }
if [ "${P2P:-}" = true ]; then
  run DeployP2p.s.sol
  run DeployP2p.s.sol
  [ "$(cast call "$(json "$RECORD" p2p.midnight)" "configurator()(address)" --rpc-url "$LOCAL")" = "$OWNER_MULTISIG" ] ||
    { echo "FAILED: Midnight has the wrong owner"; exit 1; }
fi
python3 - "$FOUNDRY_BROADCAST" <<'PY'
import glob, json, sys
# Each run is also stored as run-latest.json, so count each transaction once.
gas = {r["transactionHash"]: int(r["gasUsed"], 16)
       for f in glob.glob(sys.argv[1] + "/**/*.json", recursive=True) for r in json.load(open(f)).get("receipts", [])}
print(f"Transactions: {len(gas)}. Gas: {sum(gas.values()):,}. Largest: {max(gas.values()):,}. "
      f"Cost at 0.1 gwei: {sum(gas.values()) * 1e-10:.4f}")
PY
echo "REHEARSAL PASSED"
if [ "${SERVE:-}" = true ]; then
  # Four public test accounts of anvil, with tokens.
  for a in 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 0x70997970C51812dc3A010C7d01b50e0d17dc79C8 \
    0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC 0x90F79bf6EB2c4f870365E785982E1f101E93b906; do
    rpc anvil_setBalance "$a" 0x152d02c7e14af6800000
    give "$a" quote "$(whole 10000 quote)"
    [ "$(json "$CONFIG" tokens.base.wrapsNative)" = True ] || give "$a" base "$(whole 100000 base)"
  done
  rpc evm_setIntervalMining 1
  echo "The launched markets are on $LOCAL. Press Ctrl-C to stop."
  wait "$ANVIL"
fi
