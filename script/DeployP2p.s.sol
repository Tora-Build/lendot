// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {IMidnight} from "midnight/src/interfaces/IMidnight.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";
import {ICreateX} from "./lib/Interfaces.sol";

/// @notice Optional. Deploys Morpho Midnight for fixed-rate loans between two people, with its onchain approval of
/// offers (SetterRatifier) and its public list of offers (Log). Safe to run again.
/// @dev The chain must have the Osaka rules, because Midnight uses the CLZ opcode. The script stops when it has not.
contract DeployP2p is LaunchScript {
    /// @dev 0.3, the same value as in Morpho Blue. So both products have the same liquidation bonus.
    uint256 public constant LIQUIDATION_CURSOR = 0.3e18;

    error NoClz();
    error AddressMismatch(address expected, address actual);

    struct P2p {
        address midnight;
        address ratifier;
        address log;
    }

    function run() external {
        // Ask the chain itself: PUSH1 1, CLZ, PUSH0, MSTORE, PUSH1 32, PUSH0, RETURN. The call fails without Osaka.
        bytes memory zeros = vm.rpc("eth_call", '[{"data":"0x60011e5f5260205ff3"},"latest"]');
        if (zeros.length != 32 || uint256(bytes32(zeros)) != 255) revert NoClz();
        vm.setEvmVersion("osaka");
        P2p memory p = execute(loadConfig(), vm.envAddress("DEPLOYER"), vm.envAddress("OWNER_MULTISIG"));
        string memory path = _recordPath();
        if (!_isBroadcast() || !vm.exists(path)) return;
        string memory key = "p2p";
        vm.serializeAddress(key, "midnight", p.midnight);
        vm.serializeAddress(key, "ratifier", p.ratifier);
        vm.serializeAddress(key, "log", p.log);
        vm.serializeUint(key, "block", vm.getBlockNumber());
        string memory json = vm.serializeString(key, "liquidationCursor", vm.toString(LIQUIDATION_CURSOR));
        // An older record has no "p2p" key, and writeJson cannot add one.
        string memory all = vm.serializeJson("record", vm.readFile(path));
        all = vm.serializeString("record", "p2p", json);
        vm.writeJson(all, path);
    }

    function execute(Config memory c, address deployer, address owner) public returns (P2p memory p) {
        _checkChain(c);
        if (owner == address(0)) revert OwnerIsZero();
        // One transaction deploys Midnight, sets it up and gives it to the owner. Nobody can act in between.
        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeCall(IMidnight.enableLltv, (c.lltv));
        calls[1] = abi.encodeCall(IMidnight.enableLiquidationCursor, (LIQUIDATION_CURSOR));
        calls[2] = abi.encodeCall(IMidnight.setConfigurator, (owner));
        p.midnight = _deploy(c, deployer, "Midnight", _code("Midnight"), abi.encodeCall(IMidnight.multicall, (calls)));
        p.ratifier =
            _deploy(c, deployer, "SetterRatifier", bytes.concat(_code("SetterRatifier"), abi.encode(p.midnight)), "");
        p.log = _deploy(c, deployer, "Log", _code("Log"), "");
    }

    function _code(string memory name) private view returns (bytes memory) {
        return vm.getCode(string.concat(name, ".sol:", name));
    }

    function _deploy(Config memory c, address deployer, string memory name, bytes memory initCode, bytes memory data)
        private
        returns (address target)
    {
        target = _predict(c, deployer, name, initCode);
        if (target.code.length > 0) {
            console.log("Skip, already deployed:", name, target);
            return target;
        }
        ICreateX createX = ICreateX(c.createX);
        vm.broadcast(deployer);
        address actual = data.length == 0
            ? createX.deployCreate2(_salt(deployer, name), initCode)
            : createX.deployCreate2AndInit(_salt(deployer, name), initCode, data, ICreateX.Values(0, 0));
        if (actual != target) revert AddressMismatch(target, actual);
        console.log("Deployed:", name, target);
    }
}
