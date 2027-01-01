# Parameters

This page explains how to choose the values in `config/<chain id>.json`. The measured numbers of a deployment are on its own page, for example [DotOne](deployments/dotone.md).

| Parameter | Default | Can it change later? |
| --- | --- | --- |
| LLTV (maximum loan to value) | Your decision, see below | No. A new market can have another value |
| TWAP (time-weighted average price) window | 3,600 s (60 minutes) | No |
| Pool observation cardinality | window + 1 | It can only grow |
| Fee on interest | 10% | Yes, 0% to 25%, by the owner |
| Fee recipient | The owner multisig | Yes, by the owner |
| Dead supply and opening loan | 0.001 and 0.0001 of the loan token, for 18 decimals | Not needed later |
| Interest model | AdaptiveCurveIrm v1.0.0 | No. It has no settings |

## Measure the pool first

The pool is the only price source and the place where liquidators sell. Before you choose anything, find out:

- **Who owns the liquidity?** A holder of most of it can remove it at any time. No parameter protects against that account.
- **How much money moves the price to the end of the liquidity?** Outside the range of all positions the price moves at no cost.
- **How old is the pool?** A pool that never had a crash gives no measured fall.
- **What can the issuer of each token do?** Pause, block, replace the code.

`test/unit/Scenarios.t.sol` computes attack cost, crash loss and liquidation depth from a snapshot of a real pool. To use it for another pool, replace the files in `test/fixtures/505/` and the addresses in `test/base/LocalDex.sol`. Print the numbers with:

```sh
forge test --match-path test/unit/Scenarios.t.sol -vv
```

## LLTV

The price is an average, so it is late. After a sudden fall the loan can be larger than its collateral before the first liquidation. A higher LLTV gives borrowers more money and gives lenders more risk.

This table is for a loan at its limit, a 60 minute window and a price that drops at once and stays low. It depends only on the drop, not on the pool. Price impact is left out, so a large position can do worse.

| Sudden drop | Bad debt at 38.5% | at 62.5% | at 70% |
| --- | --- | --- | --- |
| 25% | 0% | 0% | 0% |
| 40% | 0% | 4.4% | 14.7% |
| 50% | 0% | 20.3% | 29.1% |

- While the average is still high, anyone can buy the fallen token and borrow against the old price. This starts at a drop larger than `1 - LLTV` inside one window. Bad debt starts at almost the same point.
- A slow fall is not a problem, whatever its size. Loans are liquidated on the way down.
- The second market has the same risk in the other direction.
- The liquidation bonus follows from the LLTV: `min(1.15, 1 / (1 - 0.3 x (1 - LLTV)))`. At 62.5% it is 12.7%, at 38.5% it is 15%.
- The Morpho owner can enable any value below 100%.

## Window: 60 minutes

A move inside one block has no effect on the average, so a flash loan does not work. But an attacker who **holds** a false price long enough can take more from the market than the collateral is worth, and can also liquidate safe borrowers. The time needed grows with the window, and falls with a higher LLTV and with a price range that has no liquidity.

A longer window makes this harder. Its price is a later liquidation after a crash. In the tests, 30 and 60 minutes give almost the same bad debt, so 60 is the better choice.

**Add a full-range position.** It gives the price a cost at every level. In the DotOne numbers, a position of 50,000 USDT makes the attack about 6 times longer.

## Cardinality: window + 1

The pool stores at most one observation for each block timestamp, and timestamps are whole seconds. So `window + 1` slots always cover the window, at any block time. `test_windowPlusOneIsAlwaysEnough` proves this, and proves that one slot less can fail.

Each slot costs about 22,400 gas, about 80 million in total. `oracle.cardinalityBatch` is the number of slots in one transaction. 500 slots need about 11 million gas, which also fits under the limit of EIP-7825.

Setup order:

1. Raise the cardinality with `PreparePool`.
2. Make the pool write one observation. Add or remove liquidity in range, or make a swap that changes the tick. A small swap inside one tick writes nothing. One write is enough only if the pool wrote nothing during step 1, see [deploy.md](deploy.md#if-the-pool-needs-many-more-writes).
3. Wait one window. Then deploy the price adapters. Their constructor reverts if the price does not work yet.

## Fee: 10%

Morpho allows 0% to 25% of the interest. Borrowers pay the same rate with or without the fee. It is paid as supply shares to the fee recipient, and earns interest until it is withdrawn.

The interest model aims at 90% use of the supply. It starts at 4% a year at that level, and then adapts.

## Dead supply and opening loan

- **Dead supply.** `Configure` supplies a very small amount for a dead address in each market. Nobody can withdraw it, so nobody can use an empty market to change the price of supply shares.
- **Opening loan.** Morpho warns about markets with less than 1e4 units of loans. There anyone can add borrow shares for nothing, about 108 calls, until each new loan fails. No funds are lost. `Configure` opens a very small loan in each market. The deployer never repays it. The collateral is 100 times the loan, and in the tests it is still safe after 10 years.
- **The limit of the opening loan.** Anyone can repay it, because Morpho lets everybody repay for everybody. Then the attack works again. So it stops an accident or a simple attack, not a patient attacker. The real protection is a real loan: to remove it, the attacker must pay it back in full. [operations.md](operations.md#if-new-loans-fail) has the advice and the repair.

**The amounts are in base units of the loan token.** For a token with few decimals, choose them by hand. The opening loan must be at least 1e4 units and not more than the dead supply.
