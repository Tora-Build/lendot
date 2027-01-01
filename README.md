# Lendot

Isolated lending markets for any EVM chain that has a Uniswap V3 type pool. It joins audited contracts that are not changed:

- **Morpho Blue** holds the money and the rules.
- **AdaptiveCurveIrm** sets the interest rate.
- **Euler's UniswapV3Oracle** reads a time-weighted average price (TWAP) from the pool.

It is for a chain that has a DEX, but no lending market and no price feed yet. One configuration file describes the chain and a pair of tokens. The scripts then launch two markets: lend the quote token against the base token, and the other direction.

The core contracts are the **original bytes of Morpho**, and everybody can [prove it with one command](#bytecode-proof).

## Audits

These reports cover the code that holds the money, sets the rate, reads the price and joins the steps of a transaction:

| Code | Reports |
| --- | --- |
| Morpho Blue | [OpenZeppelin](https://github.com/morpho-org/morpho-blue/blob/main/audits/2023-10-13-morpho-blue-and-speed-jump-irm-open-zeppelin.pdf), [Cantina review](https://github.com/morpho-org/morpho-blue/blob/main/audits/2023-11-13-morpho-blue-cantina-managed-review.pdf), [Cantina competition](https://github.com/morpho-org/morpho-blue/blob/main/audits/2024-01-05-morpho-blue-cantina-competition.pdf), [formal verification with Certora](https://github.com/morpho-org/morpho-blue/tree/main/certora) |
| AdaptiveCurveIrm | [OpenZeppelin](https://github.com/morpho-org/morpho-blue-irm/blob/v1.0.0/audits/2023-09-27-morpho-blue-and-speed-jump-irm-open-zeppelin.pdf), [Cantina](https://github.com/morpho-org/morpho-blue-irm/blob/v1.0.0/audits/2023-11-14-morpho-blue-irm-cantina-managed-review-draft.pdf) |
| Bundler3, GeneralAdapter1 | [Spearbit](https://github.com/morpho-org/bundler3/blob/main/audits/2025-01-02-bundler3-spearbit.pdf), [Spearbit, update](https://github.com/morpho-org/bundler3/blob/main/audits/2025-02-17-bundler3-update-spearbit.pdf), [OpenZeppelin](https://github.com/morpho-org/bundler3/blob/main/audits/2025-02-18-bundler3-with-update-open-zeppelin.pdf) |
| UniswapV3Oracle | [OpenZeppelin, ChainSecurity, Omniscia, yAudit and others](https://github.com/euler-xyz/euler-price-oracle/tree/63f20a44d2b2c15d186101850ed62d5a6215e4a9/audits) |

Two small contracts are ours: the price adapter, which only passes on the price, and the liquidator, which holds no user funds. See [what is audited and what is new](#what-is-audited-and-what-is-new).

## Deployments

| Chain | Id | Pair | Status | Numbers and risks |
| --- | --- | --- | --- | --- |
| DotOne Smart Chain | 505 | WDOTO / USDT | Planned, not deployed | [docs/deployments/dotone.md](docs/deployments/dotone.md) |

Anyone can use this code on another chain: [docs/new-chain.md](docs/new-chain.md).

## How it works

```mermaid
flowchart LR
  L[Lenders] -->|supply| M[Morpho Blue]
  M -->|loan + interest| L
  B[Borrowers] -->|collateral, repay| M
  M -->|loan| B
  M -->|part of the interest| F[Owner multisig]
  M -->|asks the price| A[MorphoTwapOracle]
  A --> E[UniswapV3Oracle]
  E -->|average price| P[(Uniswap V3 type pool)]
  M -->|asks the rate| I[AdaptiveCurveIrm]
  Q[Liquidator] -->|repays unsafe loans| M
  Q -->|sells collateral| P
```

- Each market is isolated. A loss in one does not touch the lenders of the other.
- The LLTV (maximum loan to value), oracle and interest model of a market can never change.
- The owner can set only the fee, from 0% to 25% of the interest, and its recipient, and allow more values for new markets. The owner cannot move user funds.

**Example.** Lenders supply 100,000 and 90,000 is borrowed. At this use of 90% the rate starts at 4% a year. Borrowers pay 3,600 in one year. With a fee of 10%, the owner gets 360 and lenders get 3,240. This leaves out compound interest. The rate moves up when more than 90% is borrowed, and down when less is borrowed.

## What is audited and what is new

| Contract | Source and version | Reviews by others | Our proof |
| --- | --- | --- | --- |
| Morpho Blue | [morpho-org/morpho-blue](https://github.com/morpho-org/morpho-blue/tree/019087435a57416792e0d6f074f65ca01c394a90) `0190874` | [OpenZeppelin, Cantina and others](https://github.com/morpho-org/morpho-blue/tree/019087435a57416792e0d6f074f65ca01c394a90/audits), [formal verification](https://github.com/morpho-org/morpho-blue/tree/019087435a57416792e0d6f074f65ca01c394a90/certora) | Original bytes from Ethereum |
| AdaptiveCurveIrm | [morpho-org/morpho-blue-irm](https://github.com/morpho-org/morpho-blue-irm/tree/v1.0.0) `v1.0.0` | [OpenZeppelin, Cantina](https://github.com/morpho-org/morpho-blue-irm/tree/v1.0.0/audits), under its older name SpeedJumpIrm | Original bytes from Ethereum |
| UniswapV3Oracle | [euler-xyz/euler-price-oracle](https://github.com/euler-xyz/euler-price-oracle/tree/63f20a44d2b2c15d186101850ed62d5a6215e4a9) `63f20a4` | [OpenZeppelin, ChainSecurity, Omniscia, Spearbit (draft) and others](https://github.com/euler-xyz/euler-price-oracle/tree/63f20a44d2b2c15d186101850ed62d5a6215e4a9/audits) | Same code as the build in Euler's repository, except the metadata |
| Bundler3 + GeneralAdapter1 (optional) | [morpho-org/bundler3](https://github.com/morpho-org/bundler3/tree/b4014349e3527f44ceaab697b26e29f2b11457f3) `b401434` | [Spearbit, OpenZeppelin](https://github.com/morpho-org/bundler3/tree/b4014349e3527f44ceaab697b26e29f2b11457f3/audits) | Every byte as on Ethereum and Base |
| Safe, the multisig (already on the chain) | [safe-global/safe-smart-account](https://github.com/safe-global/safe-smart-account) | [Audits in the Safe repository](https://github.com/safe-global/safe-smart-account/tree/main/docs) | The scripts compare its code with the hash in the configuration |
| **MorphoTwapOracle** | [src/MorphoTwapOracle.sol](src/MorphoTwapOracle.sol) | **None. New code**, about 15 lines of logic | Tests only |
| **Liquidator** | [src/Liquidator.sol](src/Liquidator.sol), based on Morpho's `LiquidationSnippets` | **None. New code.** Holds no user funds | Tests only |

**Why the price adapter is needed.** Morpho asks its oracle one question, `price()`. Euler's oracle answers another one, `getQuote()`. The adapter only passes the question on. We looked for an audited contract that does this and found none. The nearest public one reads a fixed average of one minute, has no audit in its repository, and is much easier to manipulate.

An audit covers one version of the code and gives no guarantee. We did not check that each report covers exactly the version used here. Auditors and Euler warn that this oracle is only as good as the pool behind it.

### Bytecode proof

The scripts deploy **the original bytes**. For Morpho Blue and AdaptiveCurveIrm these are the bytes that Morpho itself sent to Ethereum. So the code on a new chain is equal to the original, byte for byte. Only the values that are set at deployment are different, such as the address of Morpho in the interest model.

**After a launch,** anybody can check it. This needs only Python 3, no build and no key:

```sh
python3 script/check-original.py 505
```

It reads the code from both chains, compares every byte, and prints each value that was set at deployment. `RPC_URL`, `ETH_RPC_URL` and `BASE_RPC_URL` change the RPCs.

| Contract | Original |
| --- | --- |
| Morpho Blue | [`0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb`](https://etherscan.io/address/0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb#code) on Ethereum |
| AdaptiveCurveIrm | [`0x870aC11D48B15DB9a138Cf899d20F13F79Ba00BC`](https://etherscan.io/address/0x870aC11D48B15DB9a138Cf899d20F13F79Ba00BC#code) on Ethereum |
| Bundler3 | [`0x6566194141eefa99Af43Bb5Aa71460Ca2Dc90245`](https://etherscan.io/address/0x6566194141eefa99Af43Bb5Aa71460Ca2Dc90245#code) on Ethereum |
| GeneralAdapter1 | [`0xb98c948CFA24072e58935BC004a8A7b376AE746A`](https://basescan.org/address/0xb98c948CFA24072e58935BC004a8A7b376AE746A#code) on Base |

**Before a launch,** the offline tests prove three things: the bytes in `script/lib/audited/` give the same code as the originals, the source in `lib/` builds that code, and the comparison sees a change of one byte.

```sh
forge test --match-path 'test/unit/{AuditedCode.t.sol,build/*}'
```

Our own build of Morpho Blue and AdaptiveCurveIrm differs from the original only in the metadata at the end. That is a hash of comments and settings, and it never runs. UniswapV3Oracle comes from our build: it is equal to the build that Euler publishes, except this metadata.

## Quick start

You need [Foundry](https://getfoundry.sh) 1.9.0, git and Python 3. In a clone of this repository:

```sh
git submodule update --init --depth 1
git -C lib/bundler3 submodule update --init --depth 1 lib/morpho-blue lib/openzeppelin-contracts lib/permit2
git -C lib/bundler3/lib/permit2 submodule update --init --depth 1 lib/solmate
git -C lib/euler-price-oracle submodule update --init --depth 1 lib/openzeppelin-contracts lib/solady lib/v3-core lib/v3-periphery
git -C lib/morpho-blue-irm submodule update --init --depth 1 lib/morpho-blue
forge build
forge test
```

The five `git` commands get only what the build needs. `git submodule update --init --recursive` also works, but downloads much more.

To get a local chain with both markets, for an app or a bot:

```sh
SERVE=true script/rehearse.sh
```

It forks the chain, runs the full launch and keeps the chain on `http://127.0.0.1:8605`. The addresses are in `deployments/local.json`. `PORT`, `CHAIN_ID` and `RPC_URL` change the defaults.

## Tests

| Command | What | Network |
| --- | --- | --- |
| `forge test --no-match-path 'test/fork/*'` | Unit, fuzz, invariant, attack and crash tests, on real DEX bytecode | No |
| `forge test --match-path test/unit/Scenarios.t.sol -vv` | Prints attack cost, crash loss and liquidation depth of a real pool | No |
| `FORK_RPC_URL=https://rpc.dotone.online forge test --match-path 'test/fork/*' -j 1` | Launch scripts and a full loan on a fork of chain 505 | Yes |
| `script/rehearse.sh` | All launch steps on a local fork | Yes |

Without `FORK_RPC_URL` the fork tests are skipped. They use one fixed block. If the RPC does not have it any more, set `FORK_BLOCK` to a recent one. CI runs the offline tests on each pull request. The fork tests run only by hand.

## Launch steps

The numbers are the step numbers of [docs/deploy.md](docs/deploy.md), which has the exact commands and checks.

- Before: write the configuration, create the multisig, and rehearse.
- Step 1, `PreparePool`: raise the price history of the pool.
- Step 2: add a full-range position to the pool, then wait one window.
- Step 3, `Deploy`: Morpho, interest model, oracle and two price adapters.
- Step 4, `Configure`: create both markets, set the fee.
- Step 5, `Handover`: give Morpho to the multisig. The deployer cannot undo this.
- Step 6, `HealthCheck`: read-only check of everything.
- Step 7, `DeployLiquidator`, then start a liquidation bot.

## Documents

- [Architecture](docs/architecture.md): contracts, powers, price path, deployment record
- [Parameters](docs/parameters.md): how to choose each value
- [Risks](docs/risks.md): pool price, crashes, token issuers and more. Read it before you launch or use a market
- [Add a chain](docs/new-chain.md)
- [Deployment](docs/deploy.md)
- [P2P loans](docs/p2p.md): optional, for chains with the Osaka rules
- [Operations](docs/operations.md): fee, bot, and what to do in a problem
- [Security](SECURITY.md)

## License

GPL-2.0-or-later, see [LICENSE](LICENSE). Libraries keep their own licences, see [NOTICE](NOTICE).
