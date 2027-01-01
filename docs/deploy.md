# Deployment

This page is the launch plan for a chain that has a file in `config/`. To add one, read [new-chain.md](new-chain.md). All steps ran on a local fork, not yet on a live chain.

| Step | Who signs | What | Can it be undone? |
| --- | --- | --- | --- |
| Before | Signers | Create the multisig and test it | Not needed |
| 1 | Deployer | Raise the pool history to window + 1 slots | No, but it harms nothing |
| 2 | Liquidity provider | Add a full-range position. Wait one window | Yes, remove the position |
| 3 | Deployer | Deploy 5 contracts, and prove their code | No. Unused contracts harm nothing |
| 4 | Deployer | Configure Morpho and create both markets | Fee and recipient: yes. Markets, LLTV, interest model: no |
| 5 | Deployer | **Give Morpho to the multisig** | **Only by the multisig** |
| 6 | Nobody | Health check | Sends nothing |
| 7 | Deployer | Deploy the liquidator, start a bot | No, but you can deploy a new one |

Total for the deployer: about 30 to 36 transactions and about 92 million gas, with Bundler3 and the liquidator. Step 2 is not included. Read the notes of your chain too, for example [DotOne](deployments/dotone.md#launch-notes).

## Before you start

1. Read [risks.md](risks.md) and [parameters.md](parameters.md). Compare the pool with the numbers of your deployment page.
2. Build and test. See the [README](../README.md#quick-start).
3. Create the deployer account. Use a new account, or a hardware wallet with `--ledger` in place of `--account deployer`.

   ```text
   cast wallet import deployer --interactive
   ```

   It asks for the key and a password, and saves an encrypted file on this computer. Do not send the key to anybody and do not write it in this folder. After step 5 this account has no power.

4. Send the deployer native coins for gas, and a little of both tokens. The deployer pays the dead supply of each market, and the collateral of each opening loan, which is worth 100 times the loan. If a token wraps the native coin, the scripts wrap what they need.
5. Copy `.env.example` to `.env`. Fill in `RPC_URL`, `DEPLOYER`, `OWNER_SIGNERS` and `LIQUIDATOR_RECIPIENT`. Never put a key in this file. Then load it in each new terminal, and again after each change. This also sets the addresses for the commands below. If your chain is not 505, set `export CHAIN_ID=...` first:

   ```sh
   . script/env.sh
   ```

6. Create the multisig and test it, see [below](#create-the-multisig). Then fill in `OWNER_MULTISIG`.
7. Rehearse on a local fork, see [below](#rehearse).

### Create the multisig

Use the Safe app of your chain. First make sure that its contracts are genuine: compare their code hashes with [safe-global/safe-deployments](https://github.com/safe-global/safe-deployments), and put them in the configuration.

1. Create an account with at least 3 signers and a threshold of 2 or more. Each signer needs an own key, on an own device, and a little gas. The deployer cannot be a signer.
2. Ask each person for the address again on a second channel.
3. **Send a test transaction:** 0 native coins to the multisig itself. It proves that the signers can sign. `Configure` and `Handover` refuse a multisig that never sent one.
4. Put the address in `OWNER_MULTISIG` and the signers in `OWNER_SIGNERS`, with commas and no spaces. Load `.env` again.

If the website is offline, the multisig still works, because it is only a contract. Another Safe app, or `cast`, can use the same address.

### Rehearse

It needs two to five minutes and must end with `REHEARSAL PASSED`.

```sh
script/rehearse.sh                # with test addresses and a test multisig
USE_ENV=true script/rehearse.sh   # with the addresses in your .env
```

Run both. The second one finds a wrong address or a wrong signer list in `.env`. It works at any time before step 3, also after steps 1 and 2.

The rehearsal does **not** test your keystores or hardware wallets, the balance of the deployer (it gets test money), or a liquidation. The [tests](../README.md#tests) cover the last one.

## How to run each script

Run each command first **without** `--broadcast`. Read the output. Then run it again with `--broadcast`.

- `--legacy` uses the gas price that the RPC gives. It is needed on a chain with a base fee of 0, where Foundry otherwise sets a gas price of 1 wei.
- `--slow` waits for each transaction and stops at the first failure. Only step 1 runs without it.
- After a failure, run the same command again with `--start-fresh`. Without it Foundry stops with "unfinished operations". Each script reads the chain first and skips what is done.
- Always use the same deployer and the same compiled code. All addresses depend on both. Do not change `foundry.toml`, `config/` or `src/` between the steps.

## Step 1. Raise the pool history

**Before:** a pool that nobody prepared stores 1 observation. The oracle cannot work.

```sh
forge script script/PreparePool.s.sol --rpc-url "$RPC_URL" --account deployer --legacy --broadcast
```

**No `--slow` here.** The transactions must be in as few blocks as possible. If the pool writes an observation between them, it later needs hundreds or thousands of writes in place of one.

The simulation reads each empty slot from the RPC, 3,600 with the default window. It can take 5 to 10 minutes. The transactions go out after it.

**After:** the fifth value is `oracle.cardinality` of the configuration, 3601 by default. The fourth value stays 1 until the pool writes again. The third value is the position of the last write. If the fourth value is between these two, read [the section below](#if-the-pool-needs-many-more-writes).

```sh
cast call $POOL "slot0()(uint160,int24,uint16,uint16,uint16,uint8,bool)" --rpc-url "$RPC_URL"
```

**If you stop here:** nothing is lost. The pool works as before.

## Step 2. Add a full-range position and wait

The pool must write one observation, and one full window must pass after it. A mint in range does the first part. It also makes the price harder to manipulate, see [parameters.md](parameters.md#window-60-minutes).

The price comes from the tick, the second value of `slot0` above. `1.0001 ** tick` is the amount of `token1` for one `token0`, in base units. Choose two amounts of the same value.

The simple way is the app of the DEX: full price range, and the multisig as the owner of the position. Or use the position manager. `lp` is the keystore name of the provider. **Set the amounts yourself, in base units.** `MIN0` and `MIN1` are the minimum amounts, for example 97%. If the price moves more, the mint reverts and you try again.

```sh
AMOUNT0=... AMOUNT1=... MIN0=... MIN1=...
TOKEN0=$(cast call $POOL "token0()(address)" --rpc-url "$RPC_URL")
TOKEN1=$(cast call $POOL "token1()(address)" --rpc-url "$RPC_URL")
SPACING=$(cast call $POOL "tickSpacing()(int24)" --rpc-url "$RPC_URL")
TICK=$((887272 / SPACING * SPACING))
LP=(--rpc-url "$RPC_URL" --account lp --legacy)
cast send $TOKEN0 "approve(address,uint256)" $POSITIONS $AMOUNT0 "${LP[@]}"
cast send $TOKEN1 "approve(address,uint256)" $POSITIONS $AMOUNT1 "${LP[@]}"
cast send $POSITIONS "mint((address,address,uint24,int24,int24,uint256,uint256,uint256,uint256,address,uint256))" \
  "($TOKEN0,$TOKEN1,$POOL_FEE,-$TICK,$TICK,$AMOUNT0,$AMOUNT1,$MIN0,$MIN1,$OWNER_MULTISIG,$(($(date +%s) + 600)))" "${LP[@]}"
```

If the base token wraps the native coin, get it first: `cast send $BASE "deposit()" --value 1ether "${LP[@]}"`. A small rest of one token stays with the provider. That is normal.

**After:** the fourth value of `slot0` is equal to the fifth. **Wait one window**, 60 minutes by default. Then run step 3 without `--broadcast`. It stops with `PoolNotReady` and the reason if it is too early.

**If you stop here:** the multisig can remove the position, see [operations.md](operations.md#remove-the-full-range-position).

### If the pool needs many more writes

`Deploy` then says `the pool must write N more time(s)` with a large N. The pool wrote during step 1, or somebody raised the history before you. Nothing is lost, but the pool uses the new slots only after N more writes. It writes at most once for each block timestamp. Normal trades do it too, so you can also wait.

This script makes the writes. The deployer needs a little of both tokens. The first run makes a very small position. Each later run sends up to 500 transactions. Run it until it says `Writes needed: 0`. This can take a long time. Then wait one window.

```sh
forge script script/WritePool.s.sol --rpc-url "$RPC_URL" --account deployer --slow --legacy --broadcast
```

## Step 3. Deploy the contracts

**Before:** the simulation prints 5 lines `Deployed:` and no error.

```sh
forge script script/Deploy.s.sol --rpc-url "$RPC_URL" --account deployer --slow --legacy --broadcast
```

Set `DEPLOY_BUNDLER=true` in `.env` if an app puts several actions in one transaction. The Lendot app does this. Bundler3 needs a token that wraps the native coin. Its Permit2 functions work only on a chain with Permit2. You can also add it later: run `Deploy.s.sol` again with this setting. The script skips what exists, and keeps the P2P contracts in the record.

**After:** `deployments/<chain id>.json` has all addresses, both market ids and the deploy block for bots. Compare them with the simulation. Commit this file.

**If you stop here:** the deployer owns an empty Morpho. Nobody can create a market, because no interest model is enabled. The same deployer always gets the same Morpho, so a later run continues with it. For a completely new start, use a new deployer and move `deployments/<chain id>.json` away.

> From here to the end of step 5 one single key owns Morpho. Do steps 3, 4 and 5 without a break.

**Then prove the code.** It must end with `All Morpho contracts have the original code.`

```sh
python3 script/check-original.py "$CHAIN_ID"
```

## Step 4. Configure

**Before:** check `OWNER_MULTISIG`, `OWNER_SIGNERS` and `FEE_RECIPIENT` one more time. An empty `FEE_RECIPIENT` means the multisig.

```sh
forge script script/Configure.s.sol --tc Configure --rpc-url "$RPC_URL" --account deployer --slow --legacy --broadcast
```

It enables the interest model and the LLTV, sets the fee recipient, creates both markets, sets the fee, and makes a very small supply for a dead address and a very small loan in each market. **Never repay this loan from the deployer.** It protects an empty market, see [parameters.md](parameters.md#dead-supply-and-opening-loan).

**After:** the last line says `NOT FINISHED: the deployer still owns Morpho`. The health check still fails, only because of the owner.

**If it stops with `BorrowSharesInflated`:** somebody attacked the empty market during the run. Run `RepairMarket`, see [operations.md](operations.md#if-new-loans-fail), then this step again.

**If something is wrong now:** fee and recipient can be changed. A market with a wrong LLTV or oracle stays for ever, but it is empty. Do not announce it. Correct `config/<chain id>.json` and run `Deploy` and `Configure` again. If the oracle settings changed, first move `deployments/<chain id>.json` away.

## Step 5. Give Morpho to the multisig

**This is the last point where the deployer can change anything.** `setOwner` has no second step. A wrong address is final.

**Before:** compare the address with the multisig that sent your test transaction.

```sh
echo "$OWNER_MULTISIG"
forge script script/Configure.s.sol --tc Handover --rpc-url "$RPC_URL" --account deployer --slow --legacy --broadcast
```

The script first checks that step 4 is complete. It prints the threshold and each signer. It refuses:

- the deployer, the zero address, and any contract without a threshold of 2 or more,
- a contract that does not run the Safe code of the configuration,
- a multisig with other signers than `OWNER_SIGNERS`, or with the deployer, a zero address or the same signer two times,
- a multisig that never sent a transaction on this chain.

## Step 6. Health check

```sh
forge script script/HealthCheck.s.sol --rpc-url "$RPC_URL"
```

It must end with `Result: FAIL, WARN 0` and the number of warnings. Read each one. The command fails if any check says `[FAIL]`.

How to read the prices: `TWAP` is the time-weighted average price of one window, which the markets use. `spot` is the price in the pool now. The difference is in basis points: 100 is 1%.

Then supply a useful amount to each market soon, and open a real loan of your own, for example of 100 dollars. The commands are in [operations.md](operations.md#use-the-markets-from-the-command-line). An empty market is easy to fill with a very small loan, and its interest rate then climbs before real users arrive. It is also easy to disturb, see [parameters.md](parameters.md#dead-supply-and-opening-loan). Keep the markets small, see [risks.md](risks.md#2-the-price-can-be-manipulated).

## Step 7. Liquidator and bot

`LIQUIDATOR_RECIPIENT` gets all liquidation profit of this contract. It cannot be changed later.

```sh
forge script script/DeployLiquidator.s.sol --rpc-url "$RPC_URL" --account deployer --slow --legacy --broadcast
```

The script writes the address to `deployments/<chain id>.json`. Commit the file. Then start a [bot and a monitor](operations.md#run-a-bot-and-a-monitor). Do not announce the markets before both run.

## Verify the source on the explorer

Then everybody can read the code on the page of each contract. This needs no key. It was not tested on a live chain yet.

**The contracts of Morpho.** This sends the original source files to a Blockscout explorer. These files give exactly the bytes in `script/lib/audited/`. Without `--send` it only shows what it would do.

```sh
python3 script/verify-source.py "$CHAIN_ID" --send
```

**Our own contracts.** Example for one price adapter, with the addresses from `deployments/<chain id>.json`. Do the same for the other adapter and for `src/Liquidator.sol:Liquidator`.

```text
forge verify-contract ADAPTER src/MorphoTwapOracle.sol:MorphoTwapOracle \
  --verifier blockscout --verifier-url https://EXPLORER/api/ \
  --constructor-args $(cast abi-encode "f(address,address,address)" SOURCE COLLATERAL LOAN)
```

## Optional: remove the owner for ever

After this nobody can change the fee, its recipient, or the lists of LLTVs and interest models. It cannot be undone, and it does not remove the power of a token issuer. The recipient keeps the fee. Read [`RenounceOwnership.s.sol`](../script/RenounceOwnership.s.sol) first.

```sh
CONFIRM_RENOUNCE=RENOUNCE forge script script/RenounceOwnership.s.sol --rpc-url "$RPC_URL"
```

For a multisig it sends nothing. It prints the call that the multisig must send.
