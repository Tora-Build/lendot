// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {IMorpho, Market, MarketParams, Id} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {SharesMathLib} from "morpho-blue/src/libraries/SharesMathLib.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";

/// @notice Only when borrowing fails with "max uint128 exceeded", or HealthCheck says that the borrow shares are not
/// normal, or that a market has no loan. Anyone can run it.
/// @dev While a market has less than 1e4 units of loans, anyone can add a very large number of borrow shares for
/// nothing. No funds are lost, but new loans overflow. This repays the shares of the accounts in BORROWERS, which
/// costs a few units, and then opens the small loan again. docs/operations.md shows how to find the accounts.
contract RepairMarket is LaunchScript {
    using MarketParamsLib for MarketParams;
    using SharesMathLib for uint256;

    /// @dev The debt of such an account is a few units. A larger debt is a real loan, and this must not pay it.
    uint256 internal constant MAX_REPAY = 1e6;

    error RealLoan(address borrower, uint256 debt);

    function run() external {
        Config memory c = loadConfig();
        address sender = vm.envAddress("SENDER");
        execute(c, predict(c, vm.envAddress("DEPLOYER")), sender, _envAddresses("BORROWERS"));
    }

    function execute(Config memory c, Deployment memory d, address sender, address[] memory borrowers) public {
        _checkChain(c);
        _requireDeployed(d);
        IMorpho morpho = IMorpho(d.morpho);
        MarketParams[2] memory m = markets(c, d);
        vm.startBroadcast(sender);
        for (uint256 i; i < 2; ++i) {
            Id id = m[i].id();
            Market memory s = morpho.market(id);
            if (_sharesAreNormal(s) && s.totalBorrowAssets >= MIN_BORROW) {
                console.log("Nothing to repair in market", i);
                continue;
            }
            for (uint256 j; j < borrowers.length; ++j) {
                _repay(c, morpho, m[i], sender, borrowers[j]);
            }
            _requireNormalShares(morpho, id);
            if (c.openingLoan[i] > 0) _openingLoan(c, morpho, m[i], c.openingLoan[i], sender);
            console.log("Repaired market", i);
        }
        vm.stopBroadcast();
    }

    function _repay(Config memory c, IMorpho morpho, MarketParams memory m, address sender, address borrower) private {
        uint256 shares = morpho.position(m.id(), borrower).borrowShares;
        if (shares == 0) return;
        Market memory s = morpho.market(m.id());
        uint256 debt = shares.toAssetsUp(s.totalBorrowAssets, s.totalBorrowShares);
        if (debt > MAX_REPAY) revert RealLoan(borrower, debt);
        _getTokens(c, m.loanToken, sender, MAX_REPAY);
        _allow(m.loanToken, sender, address(morpho), MAX_REPAY);
        morpho.repay{gas: ACCRUE_GAS}(m, 0, shares, borrower, "");
    }
}
