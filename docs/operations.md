# Operations

There is no pause button and no supply cap. In a problem you can warn people, trade, add liquidity, liquidate, and move your own money. You cannot stop a market.

Load the environment first. After the launch it also sets the addresses of the deployment, such as `MORPHO`, `ID_A` and `MARKET_A`:

```sh
. script/env.sh
```

`MARKET_A` lends the quote token against the base token. `MARKET_B` lends the base token against the quote token. The amounts use `cast to-wei`, which is for tokens with 18 decimals. For 6 decimals use `cast to-unit` or write the base units.

## Use the markets from the command line

These commands use your own account. Replace the keystore name. The amounts are examples. For the other direction use `MARKET_B`, and change `QUOTE` and `BASE`.

```sh
ME=$(cast wallet address --account YOUR_KEYSTORE)
SEND=(--rpc-url "$RPC_URL" --account YOUR_KEYSTORE --legacy)
```

**Supply** 100 quote tokens to `MARKET_A`:

```sh
cast send $QUOTE "approve(address,uint256)" $MORPHO $(cast to-wei 100) "${SEND[@]}"
cast send $MORPHO "supply($MARKET_TYPE,uint256,uint256,address,bytes)" "$MARKET_A" $(cast to-wei 100) 0 $ME 0x "${SEND[@]}"
```

**Borrow** 50 quote tokens against 10,000 base tokens. The first line is only for a base token that wraps the native coin:

```sh
cast send $BASE "deposit()" --value 10000ether "${SEND[@]}"
cast send $BASE "approve(address,uint256)" $MORPHO $(cast to-wei 10000) "${SEND[@]}"
cast send $MORPHO "supplyCollateral($MARKET_TYPE,uint256,address,bytes)" "$MARKET_A" $(cast to-wei 10000) $ME 0x "${SEND[@]}"
cast send $MORPHO "borrow($MARKET_TYPE,uint256,uint256,address,address)" "$MARKET_A" $(cast to-wei 50) 0 $ME $ME "${SEND[@]}"
```

**Read your position:** supply shares, borrow shares and collateral.

```sh
cast call $MORPHO "position(bytes32,address)(uint256,uint128,uint128)" $ID_A $ME --rpc-url "$RPC_URL"
```

**Repay everything.** Use the borrow shares, not an amount, because interest grows until the last second. The approval is a little higher than the debt.

```sh
SHARES=$(cast call $MORPHO "position(bytes32,address)(uint256,uint128,uint128)" $ID_A $ME --rpc-url "$RPC_URL" | sed -n 2p | cut -d' ' -f1)
cast send $QUOTE "approve(address,uint256)" $MORPHO $(cast to-wei 51) "${SEND[@]}"
cast send $MORPHO "repay($MARKET_TYPE,uint256,uint256,address,bytes)" "$MARKET_A" 0 $SHARES $ME 0x "${SEND[@]}"
cast send $MORPHO "withdrawCollateral($MARKET_TYPE,uint256,address,address)" "$MARKET_A" $(cast to-wei 10000) $ME $ME "${SEND[@]}"
```

**Withdraw all your supply:**

```sh
SHARES=$(cast call $MORPHO "position(bytes32,address)(uint256,uint128,uint128)" $ID_A $ME --rpc-url "$RPC_URL" | sed -n 1p | cut -d' ' -f1)
cast send $MORPHO "withdraw($MARKET_TYPE,uint256,uint256,address,address)" "$MARKET_A" 0 $SHARES $ME $ME "${SEND[@]}"
```

## Send a transaction from the multisig

Every "the multisig sends this" on this page works in this way. The commands only prepare two values, `SAFE_TO` and `SAFE_DATA`. They send nothing.

1. Print them: `echo "$SAFE_TO"; echo "$SAFE_DATA"`
2. Open the multisig in the Safe app of the chain. Choose New transaction, then Transaction Builder. Turn on custom data. Enter the address and the data. The value is 0.
3. The signers confirm it, and the last one executes it.

**Each signer runs the same command and compares the data** before signing. The website shows only what somebody entered.

## Run a bot and a monitor

Anyone can liquidate, but on a new chain nobody does it yet. So the operator must run a bot from the first day. This repository has the contract, not a bot.

- **Find the loans.** Read the `Borrow` and `SupplyCollateral` events of Morpho from `deployBlock` in the deployment record. A block that is too late hides loans. If the record has 0, use the block of the transaction that created Morpho.
- **Check them.** A loan is unsafe when the debt with interest is more than `collateral x price / 1e36 x LLTV`.
- **Close them.** Simulate `Liquidator.liquidate` first. If the pool cannot carry the full sale, try a smaller size. The caller needs only gas. The profit goes to `LIQUIDATOR_RECIPIENT`.
- **Watch.** Warn a person when the pool liquidity falls, when the pool price and the oracle price differ a lot, when a token is paused, and when the tokens in Morpho are worth more than the cost of an attack.

Two bots do no harm: the slower one fails its simulation, or its transaction reverts.

## Every day

- `forge script script/HealthCheck.s.sol --rpc-url "$RPC_URL"`. It reads only, and fails if something is wrong.
- Read the warnings of the monitor.
- Check the bot account balance.
- Compare the loans with what the pool can pay, and all tokens in Morpho with the cost of an attack. The page of the deployment has the numbers.

## Collect the fee

The fee is supply shares of the fee recipient in each market. It earns interest until it is withdrawn.

Read the shares, the first number:

```sh
cast call $MORPHO "position(bytes32,address)(uint256,uint128,uint128)" $ID_A $OWNER_MULTISIG --rpc-url "$RPC_URL"
```

Replace `SHARES` with that number. Then [send it from the multisig](#send-a-transaction-from-the-multisig). For the other market use `MARKET_B`.

```sh
SHARES=1000000
export SAFE_TO=$MORPHO SAFE_DATA=$(cast calldata "withdraw($MARKET_TYPE,uint256,uint256,address,address)" "$MARKET_A" 0 $SHARES $OWNER_MULTISIG $OWNER_MULTISIG)
```

If the call reverts with `insufficient liquidity`, most of the supply is lent out. Withdraw less, or wait.

## Change the fee

The maximum is 25%, which is `250000000000000000`. The value 0 removes the fee. The config has **one** fee for both markets, so change both. [Send](#send-a-transaction-from-the-multisig) the first call, then the second. This example sets 5%:

```sh
export SAFE_TO=$MORPHO SAFE_DATA=$(cast calldata "setFee($MARKET_TYPE,uint256)" "$MARKET_A" 50000000000000000)
```

```sh
export SAFE_TO=$MORPHO SAFE_DATA=$(cast calldata "setFee($MARKET_TYPE,uint256)" "$MARKET_B" 50000000000000000)
```

After **both** are done, change `market.fee` in `config/<chain id>.json` and run HealthCheck. Between the two calls HealthCheck fails for one market. That is correct.

## Change the fee recipient

The old recipient keeps the shares that it has. The multisig sends:

```sh
NEW_RECIPIENT=0x...
export SAFE_TO=$MORPHO SAFE_DATA=$(cast calldata "setFeeRecipient(address)" $NEW_RECIPIENT)
```

Then change `FEE_RECIPIENT` in `.env` and load it again. If not, HealthCheck fails.

## Remove the full-range position

This makes the price cheaper to manipulate. Do it only if you close the markets, or if somebody else holds a larger one. The multisig sends two transactions. Find the position first:

```sh
TOKEN_ID=$(cast call $POSITIONS "tokenOfOwnerByIndex(address,uint256)(uint256)" $OWNER_MULTISIG 0 --rpc-url "$RPC_URL" | cut -d' ' -f1)
LIQUIDITY=$(cast call $POSITIONS "positions(uint256)(uint96,address,address,address,uint24,int24,int24,uint128,uint256,uint256,uint128,uint128)" $TOKEN_ID --rpc-url "$RPC_URL" | sed -n 8p | cut -d' ' -f1)
```

First take the liquidity out of the position. The two zeros are the minimum amounts. Set real values when the position is large. All signers must use the same deadline, a Unix time.

```sh
DEADLINE=1800000000
export SAFE_TO=$POSITIONS SAFE_DATA=$(cast calldata "decreaseLiquidity((uint256,uint128,uint256,uint256,uint256))" "($TOKEN_ID,$LIQUIDITY,0,0,$DEADLINE)")
```

Then send the tokens and the earned pool fees to the multisig:

```sh
MAX=340282366920938463463374607431768211455
export SAFE_TO=$POSITIONS SAFE_DATA=$(cast calldata "collect((uint256,address,uint128,uint128))" "($TOKEN_ID,$OWNER_MULTISIG,$MAX,$MAX)")
```

## If new loans fail

Signs: a loan reverts with `max uint128 exceeded`, HealthCheck says that the number of borrow shares is not normal, or a market has no loan at all.

While a market has less than 1e4 units of loans, anyone can add borrow shares for nothing. No funds are lost, and supply and withdraw still work. Any account can repair it, and it costs almost nothing:

```sh
export BORROWERS=0xATTACKER_1,0xATTACKER_2 SENDER=0xYOUR_ADDRESS
forge script script/RepairMarket.s.sol --rpc-url "$RPC_URL" --account YOUR_KEYSTORE --slow --legacy --broadcast
```

`BORROWERS` is the list of the accounts with borrow shares. The script checks both markets, so use the accounts of both. Get them from the `Borrow` events. The third topic is the borrower:

```sh
cast logs --from-block DEPLOY_BLOCK --address $MORPHO --rpc-url "$RPC_URL" \
  "Borrow(bytes32 indexed,address,address indexed,address indexed,uint256,uint256)" $ID_A
```

If there is only no loan, use an empty `BORROWERS`. The sender needs a little of both tokens, mostly for the collateral of the new small loan. The script refuses to repay a debt of more than 1e6 units, so it cannot pay a real loan by mistake.

**The attacker can do it again** for the price of the small loan. To stop it, keep a real loan in each market until users arrive, for example 100 dollars from your own supply. An attacker must repay all of it to you before the attack works again.

## If liquidity leaves the pool

Signs: the active liquidity falls a lot, or the loans are larger than the pool can pay.

1. Tell users now. Say that lenders can withdraw and that borrowers should repay.
2. Withdraw your own supply from the markets if you cannot restore the depth.
3. Add liquidity over the full range, or ask other providers.
4. Keep the bot running, with smaller sizes when the pool cannot carry a full sale.
5. Keep loan tokens ready for a liquidation by hand, see below.

## If the pool price and the oracle price differ a lot

A real crash and an attack look the same at first.

- **The pool price is false** compared with other places where the token trades: trade against it. This is the only thing that stops an attack, and it pays you. The attacker can need less than one minute, so only an automatic trader is fast enough.
- **The price is real:** the oracle needs up to one window to follow. Liquidations start when the difference is smaller than the liquidation bonus. Warn lenders that a sudden fall of more than `1 - LLTV` lets people borrow against the old price.

## If a token is paused, or blocks an address

This is only for a token whose issuer has this power. HealthCheck reports it when `issuer` is in the configuration.

| What | Effect | What to do |
| --- | --- | --- |
| The token is paused | It cannot move. Loans in the other token can be repaid, but this collateral cannot leave | Tell users. Ask the issuer. Expect many liquidations after the pause, because prices moved |
| Morpho is blocked | All of this token in both markets is stuck, and some issuers can destroy it | Same. Do not add supply |
| The pool or the router is blocked | No trade through it, so no automatic liquidation | Liquidate by hand |
| The profit recipient is blocked | Each liquidation of a loan in this token by `Liquidator` reverts | Deploy a new liquidator with another `LIQUIDATOR_RECIPIENT` and tell the bot |
| The fee recipient is blocked | The fee in this token cannot be sent to it | Withdraw to another receiver: the last address of the `withdraw` call |
| The token code changed | HealthCheck warns | Read the new code before you continue |

## If the oracle gives no price

Borrow, withdraw of collateral and liquidation stop. Supply, repay and withdraw of the loan token still work.

The usual reason is a pool history shorter than the window. After the launch this should not happen: the pool never lowers its number of slots, and window + 1 slots cover the window in all cases. So check the RPC first, with a second one if possible:

```sh
cast call $ORACLE_A "price()(uint256)" --rpc-url "$RPC_URL"
```

If the error is `OLD`, read `slot0` as in [deploy.md](deploy.md#step-1-raise-the-pool-history). The oracle of a market cannot be replaced. If it stays broken, create new markets with a new oracle and ask users to move.

## Liquidate by hand

Use this when the pool cannot carry the sale, for example when it has no more of the loan token. You pay the loan with your own tokens and get the collateral with the bonus.

1. Get the loan token. If it wraps the native coin, use `deposit()`.
2. Read the loan, the second number: `cast call $MORPHO "position(bytes32,address)(uint256,uint128,uint128)" $ID_B BORROWER --rpc-url "$RPC_URL"`
3. Approve Morpho for a little more than the loan.
4. Simulate with `cast call --from YOUR_ADDRESS`, then send with `cast send`. The zero is `seizedAssets`. The number after it is the borrow shares to repay.

```text
cast send $MORPHO "liquidate((address,address,address,address,uint256),address,uint256,uint256,bytes)" \
  "$MARKET_B" BORROWER 0 BORROW_SHARES 0x --rpc-url "$RPC_URL" --account YOUR_KEYSTORE --legacy
```

5. Remove the approval that is left.

If the collateral is worth less than the loan plus the bonus, use all the collateral as `seizedAssets` and 0 for the shares. Morpho then removes the rest of the loan, and the lenders lose it.

## If a key is lost or stolen

- **Bot account:** stop the bot, make a new account. The thief gets only the gas money.
- **A multisig signer:** replace the signer in the multisig at once.
- **The deployer, before Handover:** stop the launch. Start again with a new deployer. Do not announce the old addresses.
- **The deployer, after Handover:** no power is left.
