// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {IMorpho, MarketParams} from "morpho-blue/src/interfaces/IMorpho.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";
import {AuditedCode} from "./lib/AuditedCode.sol";
import {ICreateX} from "./lib/Interfaces.sol";

/// @notice Step 3 of docs/deploy.md. Deploys Morpho Blue, the interest model, the price source and one price adapter per market.
/// @dev Safe to run again: a contract that exists is skipped. The deployer owns Morpho until Handover.
/// Set DEPLOY_BUNDLER=true to add Bundler3 and GeneralAdapter1. On a chain without Permit2 the
/// Permit2 functions of GeneralAdapter1 do not work.
contract Deploy is LaunchScript {
    error PoolNotReady(string reason);
    error NoWrappedNative();
    error AddressMismatch(string name, address expected, address actual);
    error OtherDeploymentRecorded(string file, address recorded, address expected);

    function run() external {
        Config memory c = loadConfig();
        address deployer = vm.envAddress("DEPLOYER");
        string memory path = _recordPath();
        // A new compiler, a new configuration or another deployer gives other addresses. Do not start a second copy.
        if (vm.exists(path)) {
            string memory json = vm.readFile(path);
            Deployment memory p = predict(c, deployer);
            _checkRecord(path, vm.parseJsonAddress(json, ".morpho"), p.morpho);
            _checkRecord(path, vm.parseJsonAddress(json, ".markets[0].oracle"), p.oracleBaseInQuote);
            _checkRecord(path, vm.parseJsonAddress(json, ".markets[1].oracle"), p.oracleQuoteInBase);
        }
        bool existed = predict(c, deployer).morpho.code.length > 0;
        Deployment memory d = execute(c, deployer, _envBool("DEPLOY_BUNDLER"));
        if (_isBroadcast()) _record(path, c, d, existed);
    }

    function execute(Config memory c, address deployer, bool withBundler) public returns (Deployment memory d) {
        _checkChain(c);
        // CreateX hides the revert reason of a constructor, so check the pool first.
        (bool ready, string memory reason) = _oracleReady(c);
        if (!ready) revert PoolNotReady(reason);

        if (withBundler && c.wrappedNative == address(0)) revert NoWrappedNative();

        d = predict(c, deployer);
        vm.startBroadcast(deployer);
        _deploy(c, deployer, "Morpho", _morphoCode(deployer), d.morpho);
        _deploy(c, deployer, "AdaptiveCurveIrm", _irmCode(d.morpho), d.irm);
        _deploy(c, deployer, "UniswapV3Oracle", _sourceCode(c), d.source);
        _deploy(c, deployer, "OracleBaseInQuote", _oracleCode(d.source, c.base, c.quote), d.oracleBaseInQuote);
        _deploy(c, deployer, "OracleQuoteInBase", _oracleCode(d.source, c.quote, c.base), d.oracleQuoteInBase);
        if (withBundler) {
            _deploy(c, deployer, "Bundler3", AuditedCode.bundler3(), d.bundler3);
            _deploy(c, deployer, "GeneralAdapter1", _generalAdapterCode(c, d.bundler3, d.morpho), d.generalAdapter1);
        }
        vm.stopBroadcast();
        if (IMorpho(d.morpho).owner() == deployer) {
            console.log("The deployer owns Morpho now. Run Configure, then Handover.");
        }
    }

    function _deploy(Config memory c, address deployer, string memory name, bytes memory initCode, address expected)
        private
    {
        if (expected.code.length > 0) {
            console.log("Skip, already deployed:", name, expected);
            return;
        }
        address actual = ICreateX(c.createX).deployCreate2(_salt(deployer, name), initCode);
        if (actual != expected) revert AddressMismatch(name, expected, actual);
        console.log("Deployed:", name, actual);
    }

    function _checkRecord(string memory path, address recorded, address expected) private pure {
        if (recorded != expected) revert OtherDeploymentRecorded(path, recorded, expected);
    }

    /// @param existed Morpho was there before this run.
    function _record(string memory path, Config memory c, Deployment memory d, bool existed) private {
        // The bot reads events from this block, so it must not be too late. The simulation runs before the first
        // transaction, so its block is early enough. When Morpho is older than this run, only the file knows it.
        uint256 deployBlock = existed ? 0 : vm.getBlockNumber();
        address liquidator;
        string memory p2p;
        if (vm.exists(path)) {
            string memory old = vm.readFile(path);
            if (vm.keyExistsJson(old, ".deployBlock")) deployBlock = vm.parseJsonUint(old, ".deployBlock");
            if (vm.keyExistsJson(old, ".liquidator")) liquidator = vm.parseJsonAddress(old, ".liquidator");
            if (vm.keyExistsJson(old, ".p2p")) {
                p2p = vm.serializeUint("p2p", "block", vm.parseJsonUint(old, ".p2p.block"));
                p2p = vm.serializeString("p2p", "liquidationCursor", vm.parseJsonString(old, ".p2p.liquidationCursor"));
                p2p = vm.serializeAddress("p2p", "log", vm.parseJsonAddress(old, ".p2p.log"));
                p2p = vm.serializeAddress("p2p", "midnight", vm.parseJsonAddress(old, ".p2p.midnight"));
                p2p = vm.serializeAddress("p2p", "ratifier", vm.parseJsonAddress(old, ".p2p.ratifier"));
            }
        }
        if (deployBlock == 0) console.log("WARNING: the deploy block is not known. See docs/operations.md.");
        string memory k = "deployment";
        vm.serializeUint(k, "deployBlock", deployBlock);
        vm.serializeAddress(k, "liquidator", liquidator);
        vm.serializeUint(k, "chainId", c.chainId);
        vm.serializeAddress(k, "deployer", d.deployer);
        vm.serializeAddress(k, "morpho", d.morpho);
        vm.serializeAddress(k, "adaptiveCurveIrm", d.irm);
        vm.serializeAddress(k, "uniswapV3Oracle", d.source);
        vm.serializeAddress(k, "bundler3", d.bundler3.code.length > 0 ? d.bundler3 : address(0));
        vm.serializeAddress(k, "generalAdapter1", d.generalAdapter1.code.length > 0 ? d.generalAdapter1 : address(0));
        MarketParams[2] memory m = markets(c, d);
        string[] memory list = new string[](2);
        (list[0], list[1]) = (_marketJson(m[0]), _marketJson(m[1]));
        string memory all = vm.serializeString(k, "markets", list);
        // A run after DeployP2p, for example to add Bundler3, keeps the P2P contracts in the record.
        if (bytes(p2p).length > 0) all = vm.serializeString(k, "p2p", p2p);
        vm.writeJson(all, path);
        console.log("Addresses written to", path);
    }

    /// @dev The fields of `MarketParams` and the id of the market.
    function _marketJson(MarketParams memory m) private returns (string memory) {
        string memory k = vm.toString(m.oracle);
        vm.serializeAddress(k, "loanToken", m.loanToken);
        vm.serializeAddress(k, "collateralToken", m.collateralToken);
        vm.serializeAddress(k, "oracle", m.oracle);
        vm.serializeAddress(k, "irm", m.irm);
        vm.serializeString(k, "lltv", vm.toString(m.lltv));
        return vm.serializeBytes32(k, "id", keccak256(abi.encode(m)));
    }
}
