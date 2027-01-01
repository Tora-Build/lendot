# P2P loans (optional)

Fixed-rate loans between two people, with an end date. The contracts are [Morpho Midnight](https://github.com/morpho-org/midnight), release `2026-09-24`, imported as a submodule and not changed. Its audits are in `lib/midnight/audits`.

| Contract | Work |
| --- | --- |
| `Midnight` | Holds collateral, moves the loan, liquidates |
| `SetterRatifier` | A maker accepts or cancels an order with a transaction |
| `Log` | A public list of orders. Anyone can write to it, so an app must check every entry |

## The chain needs the Osaka rules

Midnight uses the `CLZ` opcode (EIP-7939). `DeployP2p.s.sol` asks the chain first and stops when the opcode is missing. `test_midnight_does_not_work_without_osaka` shows why.

## Launch

`P2P=true script/rehearse.sh` rehearses it on a local copy with the Osaka rules. On a real chain, run `DeployP2p.s.sol` after step 6 of [deploy.md](deploy.md), with `DEPLOYER` and `OWNER_MULTISIG`. One transaction deploys Midnight, enables the LLTV of the config and the liquidation cursor 0.3, and gives the ownership to the multisig.

## Before a real launch

- **Licence.** The core is under the Business Source License 1.1 until 2030-05-01 at the latest. Keep a written permission of the Morpho Association.
- **Liquidations.** Late or unsafe P2P loans need a liquidator. The liquidator of this repository works only for Morpho Blue.
- **Fees are off.** The multisig can set them. Orders of the web app refuse a continuous fee that is added later.
- The price source is the same as in the other markets, with the same [risks](risks.md).
