# Security

## Report a problem

Report it in private to the maintainers. Use **Security > Report a vulnerability** on the GitHub page of this repository. If that is not available, contact a maintainer directly. Do not open a public issue, and do not test on the live markets.

Please include the affected contract or file, the steps, and the effect. A Foundry test helps the most.

If the problem is in the code of Morpho or Euler, or in a DEX or a token, tell their teams too. This repository only uses their code and cannot fix it.

## What is in scope

- `src/MorphoTwapOracle.sol` and `src/Liquidator.sol`
- `script/`, `config/` and the code in `script/lib/audited/`
- Parameters or documents that are wrong in a dangerous way

[docs/risks.md](docs/risks.md) lists the known risks. They are not new findings.

## Status

- There is no external audit of the new code or of the full system.
- The deployed contracts cannot be upgraded or paused. A fix means new contracts, and users must move.
- There is no bug bounty.

## Keys

This repository must never hold a private key, a password or an `.env` file. Scripts sign with a Foundry keystore or a hardware wallet. CI scans the full history.

If a secret is committed, treat it as stolen. Replace it first, then remove it.
