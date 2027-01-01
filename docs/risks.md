# Risks

Do not lend or borrow more than you can lose. **Borrowers can lose all collateral too, also with a small loan** (section 2). The audits of the libraries do not cover this system. Each deployment has more risks of its own, with numbers: [DotOne](deployments/dotone.md#risks-of-this-deployment).

## 1. Everything depends on one pool

The pool gives the price and buys the collateral of a liquidation. Its liquidity belongs to other people, who can remove it at any time. Without liquidity, the price is easy to move and liquidators cannot sell. No LLTV and no window protects against an account that owns most of the pool.

## 2. The price can be manipulated

The only price source is one DEX pool. An average makes a short move useless, but not a long one.

- An attacker who holds a false price long enough can borrow more than the collateral is worth. In a pool with a narrow range this can be a matter of seconds.
- **The same false price liquidates safe borrowers.** The attacker gets the collateral at the false price, so a low loan gives more time but does not protect a borrower.
- All tokens in Morpho are exposed, not only loans: free supply and collateral.
- Protection comes from traders who trade against the false price, from a full-range position, and from small markets. The first is not guaranteed.

Euler writes in the source of this oracle that a Uniswap V3 price should not be the main source if there is another choice, and that short block times make an attack cheaper. If your chain has a good price feed for the pair, use that instead.

## 3. A token can have an issuer with power

Some tokens can be paused, can block an account, or can change their code. If the token is paused, nobody can repay, withdraw or liquidate with it. If the issuer blocks Morpho, all of this token in **both** markets is stuck.

## 4. Crashes and bad debt

The average price is late, so liquidations start late. After a sudden fall larger than about `1 - LLTV` inside one window, loans at the limit leave bad debt, and anyone can borrow against the old price. See the table in [parameters.md](parameters.md#lltv).

Morpho Blue divides bad debt between all lenders of that market, at the moment of the liquidation. There is no reserve fund.

## 5. Liquidation can fail

- A sale larger than the pool can carry is not profitable, so nobody does it.
- If the pool has no more of the loan token, only someone who already has it can liquidate.
- Liquidation needs a working bot. Anyone can run one, but nobody has to. On a new chain the operator must run one.

## 6. No supply cap and no pause

Morpho Blue has neither. Nobody can stop a market or limit its size. A limit is only advice for people.

## 7. Withdrawals can wait

If all supply is lent out, lenders must wait until someone repays or supplies. The interest rate then rises. An almost empty market is easy to fill, so its rate can climb to a high level before real use starts.

While a market has less than 1e4 units of loans, anyone can add a very large number of borrow shares for nothing, and then new loans fail. No funds are lost and anyone can repair it. See [operations.md](operations.md#if-new-loans-fail).

## 8. New code

`MorphoTwapOracle` and `Liquidator` are new and **have no external audit**. The scripts are also new. They have tests, not a proof.

## 9. Owner keys

The Morpho owner cannot take user funds. But lost or stolen owner keys mean that the fee can go to 25% of the interest, and to another address. Between `Deploy` and `Handover` one single key owns Morpho.

## 10. The chain

The chain can stop, reorganize or change its rules. If blocks stop for a long time, the first price after the restart still contains the time of the stop.
