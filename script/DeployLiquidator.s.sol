// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";
import {ICreateX} from "./lib/Interfaces.sol";
import {Liquidator} from "../src/Liquidator.sol";

/// @notice Step 7 of docs/deploy.md. Deploys the liquidator for the recorded Morpho. Safe to run again.
/// @dev LIQUIDATOR_RECIPIENT gets all the profit and cannot be changed later. Another recipient gives another address.
contract DeployLiquidator is LaunchScript {
    error RecipientIsZero();
    error AddressMismatch(address expected, address actual);

    function run() external {
        address liquidator = execute(loadConfig(), vm.envAddress("DEPLOYER"), vm.envAddress("LIQUIDATOR_RECIPIENT"));
        string memory path = _recordPath();
        if (_isBroadcast() && vm.exists(path) && vm.keyExistsJson(vm.readFile(path), ".liquidator")) {
            vm.writeJson(vm.toString(liquidator), path, ".liquidator");
            console.log("Address written to", path);
        }
    }

    function execute(Config memory c, address deployer, address recipient) public returns (address liquidator) {
        _checkChain(c);
        Deployment memory d = predict(c, deployer);
        _requireDeployed(d);
        if (recipient == address(0)) revert RecipientIsZero();

        bytes memory initCode =
            bytes.concat(type(Liquidator).creationCode, abi.encode(d.morpho, c.swapRouter, recipient));
        liquidator = _predict(c, deployer, "Liquidator", initCode);
        if (liquidator.code.length > 0) {
            console.log("Skip, already deployed: Liquidator", liquidator);
            return liquidator;
        }
        vm.broadcast(deployer);
        address actual = ICreateX(c.createX).deployCreate2(_salt(deployer, "Liquidator"), initCode);
        if (actual != liquidator) revert AddressMismatch(liquidator, actual);
        console.log("Deployed: Liquidator", liquidator);
        console.log("Profit goes to", recipient);
    }
}
