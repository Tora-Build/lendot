# Architecture

## Contracts

| Contract | Can it change? | Who has power over it |
| --- | --- | --- |
| `Morpho` | No proxy, no upgrade | The owner (a multisig) can do only what is listed below |
| `AdaptiveCurveIrm` | Immutable, no owner | Nobody |
| `UniswapV3Oracle` | Immutable, no owner | Nobody. It reads one fixed pool with one fixed window |
| `MorphoTwapOracle`, one for each market | Immutable, no owner, no storage | Nobody |
| `Liquidator` | Immutable, no owner. The profit address is fixed | Nobody. Anyone can call it |
| `Bundler3`, `GeneralAdapter1` (optional, off by default) | Immutable, no owner | Nobody |
| Safe, the multisig | Existing contracts on the chain. The signers can change the signers and the threshold | Its signers |
| DEX pool | Existing contract, not part of this repository | The DEX factory owner can set the protocol fee of the pool |
| Base and quote token | Existing contracts, not part of this repository. **Some tokens are upgradeable, can be paused, or can block accounts** | Their issuers. See the page of the deployment |

## What the Morpho owner can do

- Set the fee of a market, from 0% to 25% of the interest.
- Change the fee recipient.
- Allow more LLTV values and interest models for new markets. This cannot be undone.
- Give the ownership to another address. This is one step, with no confirmation from the new owner.

The owner cannot pause a market, move user funds, change a price, or change the LLTV, oracle or interest model of a market. So there is also **no emergency stop**.

Anyone can create more markets with the enabled LLTV and interest model, with any token and any oracle. Such a market is not reviewed by anybody. Always compare the market id.

## Price path

```mermaid
sequenceDiagram
    participant U as User
    participant M as Morpho Blue
    participant A as MorphoTwapOracle
    participant E as UniswapV3Oracle
    participant P as DEX pool
    U->>M: borrow / withdrawCollateral / liquidate
    M->>A: price()
    A->>E: getQuote(1e36, collateral, loan)
    E->>P: observe([3600, 0])
    P-->>E: tick sums now and 60 minutes ago
    E-->>A: loan units for 1e36 collateral units
    A-->>M: price, scaled by 1e36
```

Morpho Blue wants "loan base units for one collateral base unit, times 1e36". The Euler oracle answers "how much is this amount worth". So the adapter asks for 1e36 units and returns the answer without any calculation. This works for any token decimals.

The oracle price is a TWAP, a time-weighted average price. It is the geometric mean of the last 60 minutes. It has no fallback, no limit on its movement and no second source.

`supply`, `withdraw` of the loan token, `repay` and `supplyCollateral` do not read the price. They work also when the oracle fails.

## The two markets

One pool and one `UniswapV3Oracle` serve both. Each market has its own adapter, because Morpho Blue does not tell the oracle which direction it wants.

The markets are isolated. A loss in one does not touch the lenders of the other. But they depend on the same pool, so one attack on the pool can hit both.

## Liquidation path

```mermaid
sequenceDiagram
    participant B as Bot (or anyone)
    participant L as Liquidator
    participant M as Morpho Blue
    participant R as DEX router
    B->>L: liquidate(market, borrower, size, minProfit)
    L->>M: liquidate(...)
    M->>L: collateral, then callback
    L->>R: sell the collateral
    R-->>L: loan token
    M->>L: takes the repayment
    L-->>L: send the profit to the fixed recipient
```

All of this is one transaction. If the sale does not give the repayment plus `minProfit`, everything reverts. The caller needs only gas.

## Addresses

All contracts are deployed with CREATE2 through CreateX.

- The salt contains the deployer and CreateX adds the chain id. Another account gets other addresses, so nobody can take ours.
- The address depends on the creation code and the arguments. So code at the expected address is always the result of the expected creation code.
- All addresses are known before the deployment. The scripts use this to find what is already done, so each script can run again.

Creation code of the audited contracts is stored in `script/lib/audited/`, with a pinned hash in [`AuditedCode.sol`](../script/lib/AuditedCode.sol). See "Bytecode proof" in the [README](../README.md#bytecode-proof).

## Folders

| Path | Content |
| --- | --- |
| `src/` | The two new contracts. `src/imports/` only makes Foundry build the libraries with the right settings |
| `script/` | One script for each launch step, two repair scripts (`WritePool`, `RepairMarket`), and `rehearse.sh`, which runs the launch on a local fork |
| `config/` | One file for each chain: addresses, parameters and code hashes |
| `deployments/` | Written by the deploy script. See [the format](#deployment-record) |
| `test/unit`, `invariant`, `liquidator` | Offline tests on real DEX bytecode |
| `test/fork` | Tests of the scripts on a fork |
| `lib/` | Pinned libraries, never edited |

## Deployment record

`deployments/<chain id>.json` is for apps and bots. A contract that is not deployed has the zero address.

```json
{
  "chainId": 505,
  "deployBlock": 1,
  "deployer": "0x...",
  "morpho": "0x...",
  "adaptiveCurveIrm": "0x...",
  "uniswapV3Oracle": "0x...",
  "liquidator": "0x...",
  "bundler3": "0x0000000000000000000000000000000000000000",
  "generalAdapter1": "0x0000000000000000000000000000000000000000",
  "markets": [
    { "id": "0x...", "loanToken": "0x...", "collateralToken": "0x...", "oracle": "0x...", "irm": "0x...", "lltv": "625000000000000000" }
  ]
}
```

There are two markets. The first lends the quote token against the base token. The second is the other direction.
