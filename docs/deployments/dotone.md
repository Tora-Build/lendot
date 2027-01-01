# DotOne Smart Chain (id 505)

**Status: planned, not deployed.** This page has the facts and the numbers of one deployment. The [general documents](../../README.md#documents) explain how the system works. The configuration is [config/505.json](../../config/505.json).

The base token is WDOTO, which wraps the native coin DOTO. The quote token is USDT. Both have 18 decimals. This project is not affiliated with or endorsed by DotOne, its DEX or Tether.

- [Risks of this deployment](#risks-of-this-deployment)
- [Parameters](#parameters)
- [Pool](#pool-today) and [its history](#pool-history)
- [Attack cost and time](#window-60-minutes)
- [Crash tests](#lltv-70-on-both-markets)
- [How much can be liquidated](#how-much-can-be-liquidated)
- [Launch notes](#launch-notes)
- [Addresses](#addresses)

## Risks of this deployment

Read these together with the general [risks](../risks.md).

1. **One account owns about 99% of the active pool liquidity** and held enough DOTO to push the pool price to the end of its range. It can break both markets.
2. **The price comes from one DEX pool.** With about 16 million USDT, an attacker who holds a false price for 14 seconds can take money from lenders, if nobody trades against it. **Safe borrowers are hit too:** a false price for about 90 seconds can take all their collateral, also when the loan is only 10% of it.
3. **The pool is about 20 days old.** Its price has almost only gone up, so it has never shown a crash. Ten days ago it had about 95% less liquidity.
4. **USDT on this chain has an owner** who can pause it, block Morpho and destroy the blocked funds.
5. **There is no pause and no supply cap.** Nobody can stop a market.
6. **A fall of DOTO of more than about 30% within one hour leaves bad debt**, and lenders pay for it. After a fall of 50% it is about 29% of the largest loans.

- **The large account can remove its liquidity at any time.** It owns the 12 largest positions. Without liquidity, the price is easy to move and liquidators cannot sell. No LLTV and no window protects against this account.
- **All tokens in Morpho are exposed to a false price**, not only loans. Keep the USDT in Morpho below about 92,000 and the WDOTO below about 143,000 USDT of value, at the pool of 30 December 2026. With 95% less liquidity, as from 17 to 22 December, the attack needs only 0.8 million USDT and costs about 4,600 USDT. The code does not enforce a limit.
- **USDT is an upgradeable proxy.** One account can pause it, block any account, destroy the funds of a blocked account and replace the code. If Morpho is blocked, all USDT in both markets is stuck and can be destroyed.
- **The chain** has blocks of about 1.5 seconds, which makes an attack on an average price cheaper. No other price source for DOTO was found. The chain can stop, reorganize or change its rules. The public RPC limits the number of requests.

## Parameters

| Parameter | WDOTO collateral, USDT loan | USDT collateral, WDOTO loan |
| --- | --- | --- |
| LLTV | 70% | 70% |
| TWAP (time-weighted average price) window. In other documents: "the 60 minute average" | 3,600 s (60 minutes) | same oracle |
| Pool observation cardinality | 3,601 | same pool |
| Fee on interest | 10% | 10% |
| Dead supply | 0.001 USDT | 0.001 WDOTO |
| Opening loan | 0.0001 USDT | 0.0001 WDOTO |
| Interest model | AdaptiveCurveIrm v1.0.0 | same |
| Liquidation bonus (set by Morpho from the LLTV) | 9.9% | 9.9% |

LLTV, oracle and interest model cannot be changed after a market is created. The owner can change the fee (0% to 25%) and its recipient.

All numbers below come from `test/unit/Scenarios.t.sol`. It runs the real DEX code with the real pool liquidity of block 20,616,484 (30 December 2026). The tests call WDOTO `BASE` and USDT `QUOTE`. To print the numbers:

```sh
forge test --match-path test/unit/Scenarios.t.sol -vv
```

## Read this first

1. **One account can break both markets.** One account owns the 12 largest liquidity positions. At the time of the check it also held about 912 million native DOTO. That is more than the 708 million needed to push the pool price down to zero. These parameters do not protect against that account.
2. **Anyone with about 16 million USDT can break the USDT market in 14 seconds** if nobody trades against them. The sure cost is only about 92,000 USDT in pool fees. So a USDT supply above that amount depends on other traders to react. On the day of the check only 14.9 million USDT existed outside the pool, so the attacker had to bring some from another chain.
3. **A false price also hits safe borrowers.** After about two seconds at the edge a loan at 68% of its collateral can be liquidated, and after less than 90 seconds also a loan at 10%. The borrower can lose all collateral.
4. **The pool is young.** It was created on 10 December 2026. The price has almost only gone up since then, and most of the liquidity arrived in the last days. See [Pool history](#pool-history).
5. **The pool has no liquidity below -61% or above +35%** of the current price. Outside that range the price can move to any value at no cost.
6. **The USDT token has an owner** who can pause it, block an account and destroy the funds of a blocked account. If Morpho Blue is blocked, all USDT in it is stuck or lost.
7. Morpho Blue has no supply cap. Start small, and publish these limits next to the markets.

## Pool today

| | |
| --- | --- |
| Price | 0.0383 USDT per WDOTO |
| Content | 381.6 million WDOTO and 20.4 million USDT |
| Liquidity range | 0.0150 to 0.0519 USDT per WDOTO |
| Full-range liquidity | none |
| Observation cardinality | 1. The oracle does not work until this is raised |

### Pool history

The public RPC still served old state on 31 December 2026. So the pool was read at 46 blocks, about 11 hours apart, from its first day (block 19,453,200) to block 20,619,669:

| Date (UTC) | Price, USDT | Active liquidity, part of 30 December | USDT in the pool |
| --- | --- | --- | --- |
| 10 Dec | 0.0210 | 14% | 3.0 million |
| 15 Dec | 0.0217 | 22% | 3.6 million |
| 17 to 22 Dec | 0.0263 to 0.0294 | **4.7%** | 5.4 to 6.0 million |
| 25 Dec | 0.0324 | 20% | 8.0 million |
| 28 Dec | 0.0361 | 15% | 11.5 million |
| 29 Dec | 0.0377 | 63% | 18.6 million |
| 30 Dec | 0.0383 | 100% | 20.4 million |

- The price rose by about 82% in 20 days. The largest rise between two samples was 8.6%. The largest fall between two samples was 0.01%. **So this pool has never shown a crash, and nobody knows how it behaves in one.** Moves inside the 11 hours are not visible in this data.
- About 6.7 times more liquidity arrived between 29 and 30 December. For days before that, the pool had about 95% less than now. That is not a stress idea. It has happened, and it can happen again. So the tables below also have rows for "95% removed".
- A price that only rises gives no measured fall to choose an LLTV from. So the LLTV is a decision of the operator, and the crash tests below show what it costs.

## Cardinality: 3,601

The pool stores at most one observation for each block timestamp. Timestamps are whole seconds. So `window + 1` slots always cover the window, also if blocks become much faster than the 1.5 s of today. `test_windowPlusOneIsAlwaysEnough` proves this, and proves that one slot less can fail.

The cost is about 80 million gas in total, or about 0.008 DOTO at 0.1 gwei. One block has about 70 million, so one call is not possible. `script/PreparePool.s.sol` uses 8 calls of at most 500 new slots, about 11 million gas each.

Setup order:

1. Raise the cardinality with `script/PreparePool.s.sol`.
2. Make the pool write one observation. Add or remove liquidity in range, or make a swap that changes the tick. A small swap inside one tick writes nothing, and the new capacity stays unused. One write is enough only if the pool wrote nothing during step 1. If it did, it needs up to 3,599 more, see [deploy.md](../deploy.md#if-the-pool-needs-many-more-writes).
3. Wait 60 minutes. Then deploy the price adapters. Their constructor reverts if the price does not work yet.

## Window: 60 minutes

**Money to empty the pool.** The attacker buys or sells everything, and the price goes to the limit of the tick range.

| Liquidity | Direction | Money needed | Cost if nobody reacts |
| --- | --- | --- | --- |
| As it is | up | 15.97 million USDT | 92,000 USDT |
| 90% removed | up | 1.60 million USDT | 9,200 USDT |
| 95% removed (17 to 22 December) | up | 0.80 million USDT | 4,600 USDT |
| As it is | down | 708 million WDOTO | 143,000 USDT |
| 90% removed | down | 70.8 million WDOTO | 14,300 USDT |
| 95% removed (17 to 22 December) | down | 35.4 million WDOTO | 7,100 USDT |

The cost is the 0.3% pool fee, two times. A liquidity provider who attacks gets its part of the fee back.

**Time the price must stay there** until a loan can take more than its collateral is worth:

| Window | LLTV | WDOTO up | WDOTO down |
| --- | --- | --- | --- |
| 30 min | 38.5% | 19 s | 21 s |
| 30 min | 62.5% | 10 s | 10 s |
| 30 min | 70% | 7 s | 8 s |
| 60 min | 38.5% | 38 s | 41 s |
| 60 min | 62.5% | 19 s | 20 s |
| 60 min | 70% | **14 s** | **16 s** |

**Time until a safe borrower can be liquidated** at the false price, with the 60 minute window and 70% LLTV:

| Loan, part of the collateral value | First liquidation | Real value that the attacker gets for 100 repaid | All collateral can be taken |
| --- | --- | --- | --- |
| 68% | 2 s | 115 | 12 to 13 s |
| 45% | 18 to 19 s | 172 | 28 to 30 s |
| 26% | 39 to 42 s | 297 | 50 to 53 s |
| 10% | 77 to 82 s | 769 | 87 to 94 s |

The first number is for USDT collateral (price up), the second for WDOTO collateral (price down). So this attack starts before the attack on lenders. If the price stays false for longer, the attacker takes all collateral and repays only a part of the loan, and the lenders lose the rest. A small loan gives a borrower more time, but not safety.

One push up exposes all USDT in Morpho: free supply in one market and collateral in the other. One push down exposes all WDOTO. So compare **all tokens in Morpho** with the attack cost above, not only the loans. The sure cost today is about 92,000 USDT for the USDT in Morpho, and about 143,000 USDT for the WDOTO.

A move inside one block has no effect, so a flash loan does not work. During these seconds each holder of DOTO can sell into the pool at the false price, and the attacker pays for it. That is the real protection. 60 minutes gives two times more time than 30 minutes.

The longer window has a price. Liquidation starts later after a crash (see below). But the bad debt is the same, so 60 minutes is better here.

**Cheap improvement: add a full-range position.** It gives the price a cost at every level. This attacker has 40 million USDT, with a 60 minute window and 70% LLTV:

| Full-range position | Time needed |
| --- | --- |
| none | 14 s |
| 5,000 USDT | 71 s |
| 50,000 USDT | **94 s** |
| 500,000 USDT | 141 s |

Add about 50,000 USDT of value over the full range before the markets open, and keep it there. The mint also writes the observation of setup step 2.

## LLTV: 70% on both markets

The operator chose 70%. The reason: DOTO is the main token of its chain, so a crash of half its value in one hour would be a problem for the whole chain and not only for these markets. The first draft had 38.5%, which survives such a crash. **70% does not.** It gives borrowers almost two times more money for the same collateral, and lenders carry the risk.

70% is not one of the usual Morpho values (the nearest are 62.5% and 77%). The Morpho owner can enable any value below 100%, so this works, and the rules are the same.

The price drops at once and stays low. The loan was at its limit just before. The liquidator acts when it earns money at the real price after the swap fee. Price impact is not included. The window is 60 minutes.

| Drop | LLTV | First liquidation | Bad debt, part of the loan | Gain from the old price |
| --- | --- | --- | --- | --- |
| 25% | 38.5% | 32 min | 0% | none |
| 25% | 62.5% | 36 min | 0% | none |
| 25% | **70%** | 41 min | **0%** | none |
| 40% | 38.5% | 44 min | 0% | none |
| 40% | 62.5% | 47 min | 4.4% | 3.9% |
| 40% | **70%** | 50 min | **14.7%** | 16.3% |
| 50% | 38.5% | 49 min | 0% | none |
| 50% | 62.5% | 50 min | 20.3% | 24.7% |
| 50% | **70%** | 53 min | **29.1%** | 39.7% |

With a 30 minute window the liquidation starts in about half the time and the bad debt is almost equal.

The last column is a second risk. While the average is still high, anyone can buy WDOTO at the new low price and borrow against the old price. This can empty the market. It starts at a drop larger than `1 - LLTV` inside one window: **30%**. Bad debt starts at almost the same point.

- A slow fall is not a problem, whatever its size. Loans are liquidated on the way down. Only a fast fall hurts.
- The market with USDT collateral has the same risk in the other direction. A rise of WDOTO by 43% is equal to a drop of 30%.
- The LLTV of a market can never change. To use another value later, change `market.lltv` in `config/505.json`, enable it from the multisig and create a new market. Both can exist at the same time.

## How much can be liquidated

The most that one sale into the pool can carry before the last unit earns nothing, at 70% LLTV:

| Liquidity | Sell WDOTO collateral | Sell USDT collateral |
| --- | --- | --- |
| As it is | 211 million WDOTO for 7.7 million USDT | 10.1 million USDT for 252 million WDOTO |
| 90% removed | 21 million WDOTO for 772,000 USDT | 1.0 million USDT for 25 million WDOTO |
| 95% removed | 10.5 million WDOTO for 386,000 USDT | 504,000 USDT for 12.6 million WDOTO |

A crash uses up this depth. USDT left in the pool after the drop:

| Drop | As it is | 90% removed | 95% removed |
| --- | --- | --- | --- |
| 30% | 5.47 million | 547,000 | 273,000 |
| 50% | 1.83 million | 183,000 | 92,000 |
| 70% | 0 | 0 | 0 |

If WDOTO rises more than 35%, the pool has no WDOTO left to sell. Then a liquidator of the USDT collateral market must get WDOTO in another way, for example by wrapping native DOTO.

Keep the total borrow of USDT below about **90,000** while the liquidity is young and one account holds it. That is what the pool can still pay after a 50% crash with 95% removed, the level of 17 to 22 December. This limit is only for liquidations. The attack above needs a second limit, for all tokens in Morpho.

## Launch notes

These add to the general [launch plan](../deploy.md).

- **Gas.** The base fee is 0, so `--legacy` is needed. Without it Foundry sets a gas price of 1 wei. The network uses about 0.1 gwei.
- **Money.** Send 1 DOTO and 0.01 USDT to the deployer. The scripts need about 0.01 DOTO for gas. The dead supply and the opening loan of both markets need about 0.3 DOTO and 0.002 USDT. In the rehearsal the full launch was 34 transactions with 88.6 million gas.
- **Multisig.** DotOne has its own Safe at [multisig.dotone.online](https://multisig.dotone.online). On 31 December 2026 all 13 of its Safe 1.5.0 contracts were compared with the hashes that Safe publishes. All are genuine. The addresses are different from other chains. Other people run the website, but the multisig works without it. Each signer needs about 0.01 DOTO.
- **Pool history.** The pool stored 1 observation on 31 December 2026. In the samples of December it often wrote every few seconds, so follow the note about `--slow` in step 1.
- **Full-range position.** Add about 50,000 USDT of value. At a price of 0.0383 this is 25,000 USDT and about 652,000 WDOTO. Calculate it again on the day. In this pool WDOTO is `token0`, and the widest ticks are -887220 and 887220.
- **Health check.** It must end with `FAIL, WARN 0 1`. The one expected warning is that the main liquidity provider owns more than half of the active liquidity.
- **Bundler3.** Permit2 is not on this chain, so the Permit2 functions of GeneralAdapter1 do not work.
- **Explorer.** [DotScan](https://dotscan.one) is a Blockscout. It has the compilers that we need (0.8.19, 0.8.23 and 0.8.28) and takes the original source files. For our own contracts: `--verifier blockscout --verifier-url https://dotscan.one/api/`. Sending a source was not tested yet. Sourcify does not know this chain.
- **On the day of the launch,** compare the pool with [v3-pool.json](../../test/fixtures/505/v3-pool.json). If the main provider has removed liquidity, use the rows "90% removed" or "95% removed".

### Example

At 1 WDOTO = 0.0383 USDT you deposit 100,000 WDOTO, worth 3,830 USDT. You can borrow up to 70% of that: 2,681 USDT. If you borrow 1,500 USDT, your loan becomes unsafe when the average price falls below 1,500 / (100,000 x 0.7) = 0.0214 USDT, a fall of about 44%.

## Addresses

The contracts of this project are not deployed. The deploy script will write them to `deployments/505.json`. These contracts already exist on the chain:

| Contract | Address |
| --- | --- |
| WDOTO | [`0x044b2ED77214aeA517e811f5c80980511F8ff326`](https://dotscan.one/address/0x044b2ED77214aeA517e811f5c80980511F8ff326) |
| USDT | [`0x218Ccd2ad2450bcA719235b8fED2dBA39540CB30`](https://dotscan.one/address/0x218Ccd2ad2450bcA719235b8fED2dBA39540CB30) |
| DEX pool, 0.3% | [`0xb33aB49a8C0B1B22a6ADc8DB50595de3221C2a5c`](https://dotscan.one/address/0xb33aB49a8C0B1B22a6ADc8DB50595de3221C2a5c) |
| DEX factory | [`0x97Dbc1528EBa37d8c35ae54Bd21F2C9Fe08d6e5E`](https://dotscan.one/address/0x97Dbc1528EBa37d8c35ae54Bd21F2C9Fe08d6e5E) |
| DEX router | [`0x9d34Fe7BE11A8aa53B9a305Cf8450011Fe7be3bC`](https://dotscan.one/address/0x9d34Fe7BE11A8aa53B9a305Cf8450011Fe7be3bC) |
| CreateX | [`0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed`](https://dotscan.one/address/0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed) |
| Multicall3 | [`0xcA11bde05977b3631167028862bE2a173976CA11`](https://dotscan.one/address/0xcA11bde05977b3631167028862bE2a173976CA11) |
