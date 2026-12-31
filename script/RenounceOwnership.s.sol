// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {IMorpho, IMorphoBase} from "morpho-blue/src/interfaces/IMorpho.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";

/// @notice Optional. Removes the owner of Morpho for ever.
/// @dev After this nobody can:
/// - change the fee of a market, or set a fee on a new market
/// - change the fee recipient, also if its keys are lost
/// - enable another LLTV or another interest model
/// The markets continue to work. The owner never had power over user funds, prices or existing LLTVs, so users gain
/// only the certainty that the fee does not change. This does not remove the power of a token issuer.
/// The fee recipient keeps the fee.
/// It needs CONFIRM_RENOUNCE=RENOUNCE. A multisig cannot sign a script, so for a multisig this prints the call.
contract RenounceOwnership is LaunchScript {
    error ConfirmMissing(string needed);
    error OwnerIsNotSender(address owner, address sender);

    function run() external {
        address owner = vm.envAddress("OWNER_MULTISIG");
        Config memory c = loadConfig();
        execute(
            c,
            predict(c, vm.envAddress("DEPLOYER")),
            _envAddress("FEE_RECIPIENT", owner),
            vm.envOr("CONFIRM_RENOUNCE", string(""))
        );
    }

    function execute(Config memory c, Deployment memory d, address feeRecipient, string memory confirm)
        public
        returns (bytes memory callForMultisig)
    {
        _checkChain(c);
        _requireDeployed(d);
        IMorpho morpho = IMorpho(d.morpho);
        address owner = morpho.owner();
        if (owner == address(0)) {
            console.log("Nothing to do. Morpho has no owner.");
            return "";
        }
        console.log("This removes the owner of Morpho for ever. Nobody can then change the fee, the fee recipient,");
        console.log("the LLTV list or the list of interest models. It does not change the power of a token issuer.");
        if (keccak256(bytes(confirm)) != keccak256("RENOUNCE")) revert ConfirmMissing("CONFIRM_RENOUNCE=RENOUNCE");
        _requireConfigured(c, d, feeRecipient);

        if (owner.code.length > 0) {
            callForMultisig = abi.encodeCall(IMorphoBase.setOwner, (address(0)));
            console.log("Send this call from the multisig. Nothing was sent now.");
            console.log("to:  ", d.morpho);
            console.log("data:", vm.toString(callForMultisig));
            return callForMultisig;
        }
        vm.broadcast(owner);
        morpho.setOwner(address(0));
    }
}
