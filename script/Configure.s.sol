// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {IMorpho, MarketParams} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";

/// @notice Step 4 of docs/deploy.md. Enables the interest model and the LLTV, creates both markets, sets the fee and
/// its recipient. Then it makes a very small supply for a dead address and a very small loan in each market.
/// @dev Safe to run again: each part looks at the chain first. A failure half way leaves the deployer as owner, so
/// the next run continues. It does not change the owner. That is step 5, `Handover`, which runs only when all
/// of this is already on the chain.
contract Configure is LaunchScript {
    using MarketParamsLib for MarketParams;

    error NotOwner(address owner, address sender);

    function run() external {
        execute(loadConfig(), vm.envAddress("DEPLOYER"), _envNewOwner());
    }

    /// @param o The later owner. It is checked here too, so a wrong address stops the work early.
    function execute(Config memory c, address deployer, NewOwner memory o) public {
        _checkChain(c);
        Deployment memory d = predict(c, deployer);
        _requireDeployed(d);
        if (o.multisig == deployer) revert OwnerIsDeployer();
        IMorpho morpho = IMorpho(d.morpho);
        if (morpho.owner() == o.multisig) {
            _requireConfigured(c, d, o.feeRecipient);
            console.log("Nothing to do. Morpho is configured and the new owner has it.");
            return;
        }
        if (morpho.owner() != deployer) revert NotOwner(morpho.owner(), deployer);
        _checkOwner(c, d, o);
        if (o.feeRecipient == address(0) || o.feeRecipient == d.morpho) revert NotConfigured("bad fee recipient");
        if (o.feeRecipient.code.length == 0) console.log("WARNING: the fee recipient has no code:", o.feeRecipient);

        MarketParams[2] memory m = markets(c, d);
        vm.startBroadcast(deployer);
        if (!morpho.isIrmEnabled(d.irm)) morpho.enableIrm(d.irm);
        if (!morpho.isLltvEnabled(c.lltv)) morpho.enableLltv(c.lltv);
        // The recipient comes before the fee. A fee without a recipient is lost.
        if (morpho.feeRecipient() != o.feeRecipient) morpho.setFeeRecipient(o.feeRecipient);
        for (uint256 i; i < 2; ++i) {
            // After the LLTV is enabled, anyone can create the market. The result is the same.
            if (morpho.market(m[i].id()).lastUpdate == 0) morpho.createMarket(m[i]);
            if (morpho.market(m[i].id()).fee != c.fee) morpho.setFee{gas: ACCRUE_GAS}(m[i], c.fee);
            _deadSupply(c, morpho, m[i], c.deadSupply[i], deployer);
            if (c.openingLoan[i] > 0) _openingLoan(c, morpho, m[i], c.openingLoan[i], deployer);
        }
        vm.stopBroadcast();

        _requireConfigured(c, d, o.feeRecipient);
        _requireOpened(c, d);
        console.log("NOT FINISHED: the deployer still owns Morpho. Run Handover now.");
    }

    /// @dev The first supply belongs to nobody, so nobody can use an empty market to change the supply share price.
    function _deadSupply(Config memory c, IMorpho morpho, MarketParams memory m, uint256 target, address deployer)
        private
    {
        uint256 amount = _missingDeadSupply(target, morpho, m.id());
        if (amount == 0) return;
        _getTokens(c, m.loanToken, deployer, amount);
        _allow(m.loanToken, deployer, address(morpho), amount);
        morpho.supply{gas: ACCRUE_GAS}(m, amount, 0, DEAD, "");
    }
}

/// @notice Step 5 of docs/deploy.md. Gives Morpho to the multisig. One transaction, one step, no way back.
/// @dev It is separate from Configure on purpose. It reads the chain before it sends anything, so it cannot give away
/// a Morpho that is only half configured.
contract Handover is LaunchScript {
    error NotOwner(address owner, address sender);

    function run() external {
        execute(loadConfig(), vm.envAddress("DEPLOYER"), _envNewOwner());
    }

    function execute(Config memory c, address deployer, NewOwner memory o) public {
        _checkChain(c);
        Deployment memory d = predict(c, deployer);
        _requireDeployed(d);
        _requireConfigured(c, d, o.feeRecipient);
        if (o.multisig == deployer) revert OwnerIsDeployer();
        IMorpho morpho = IMorpho(d.morpho);
        if (morpho.owner() == o.multisig) {
            console.log("Nothing to do. The owner is already", o.multisig);
            return;
        }
        if (morpho.owner() != deployer) revert NotOwner(morpho.owner(), deployer);
        _requireOpened(c, d);
        _checkOwner(c, d, o);

        vm.broadcast(deployer);
        morpho.setOwner(o.multisig);
        console.log("Morpho now belongs to", o.multisig);
        console.log("Run HealthCheck.");
    }
}
