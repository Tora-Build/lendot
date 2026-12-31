# Add a chain

One file, `config/<chain id>.json`, describes a chain and one pair of tokens. The scripts choose it by the chain id of the RPC. Copy [config/505.json](../config/505.json) as an example.

## What the chain needs

- An EVM with the Cancun rules. `Liquidator` uses transient storage.
- A pool with the interface of Uniswap V3: `slot0`, `observe`, `increaseObservationCardinalityNext`, and a factory with `getPool`. A fork that changed the types in `slot0`, such as PancakeSwap V3, does not work without changes in the scripts.
- The V3 position manager, and a V3 `SwapRouter` with a `deadline` in `exactInputSingle`. SwapRouter02 does not have it.
- [CreateX](https://github.com/pcaversaccio/createx). It is on most chains at the same address.
- A Safe multisig. Without one, the scripts accept an owner only with an explicit unsafe confirmation.
- Tokens without a transfer fee and without changing balances.

## The file

| Key | Meaning |
| --- | --- |
| `chain` | Id, name, native coin, public RPC and explorer. The scripts use the id, the coin symbol and, for the rehearsal, the RPC |
| `tokens.base`, `tokens.quote` | Address, symbol, decimals. `wrapsNative` is true for the token that wraps the native coin. The order in the pool does not matter |
| `tokens.*.issuer` | Optional, for a token whose issuer has power. `owner`, `paused` and `blocked` are function signatures of the token, `implementation` is the reviewed code behind the proxy. HealthCheck uses them |
| `dex` | Factory, router, position manager, pool and pool fee. `mainLp` is optional: HealthCheck prints its part of the pool |
| `market` | LLTV and fee, with 18 decimals. `deadSupply` and `openingLoan` for each loan token, in its base units |
| `oracle` | Window in seconds, observation slots, and slots for each transaction |
| `safe` | Addresses of the Safe on this chain. `factory` and `fallbackHandler` are only for the rehearsal |
| `codeHash` | Hashes of the code that you reviewed. `v3Factory`, `pool` and `createX` are required. The others are optional, but without a Safe hash no multisig is accepted |
| `multicall3` | Only for apps |
| `rehearsal` | `baseHolder`, `quoteHolder`: accounts with enough of a token that does not wrap the native coin. `fullRange`: the amounts of the test position |

Get a code hash with:

```sh
cast keccak "$(cast code ADDRESS --rpc-url "$RPC_URL")"
```

**A code hash is only useful after a review.** Compare the DEX with the Uniswap source, and the Safe with the hashes in [safe-global/safe-deployments](https://github.com/safe-global/safe-deployments).

## Then

1. Choose the values with [parameters.md](parameters.md).
2. Run `CHAIN_ID=<id> script/rehearse.sh`. It does the full launch on a local fork.
3. Write the risks and numbers of this deployment in `docs/deployments/`.
4. Follow [deploy.md](deploy.md).

## What was tested

The full rehearsal and the fork tests ran on chain 505 only. `test/unit/OtherPair.t.sol` runs the deployment, configuration, handover and health check offline with another pair: the tokens in the other order, 6 decimals, and no wrapped coin. `WritePool` was tested only with 18 decimals.
