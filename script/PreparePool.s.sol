// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";

/// @notice Step 1 of docs/deploy.md. Raises the number of price observations that the pool stores.
/// @dev Safe to run again. Each new slot costs about 22,400 gas, so a batch of 500 is about 11 million.
/// After the last batch the pool must write once and one TWAP window must pass. Then step 3 can run.
///
/// If the pool writes between two batches, it must later write hundreds or thousands of times more. So send this
/// script without --slow: then all batches go out together and are in two or three blocks. If it happens anyway, this
/// script prints the number, and `WritePool` makes the writes.
///
/// All other scripts that send use this command. Add --broadcast only after a run without it looks right:
///   forge script script/<name> --rpc-url $RPC_URL --account <keystore name> --slow --legacy
/// --slow waits for each transaction and stops at the first failure.
/// --legacy uses the gas price of the RPC. On a chain with a base fee of 0, forge computes a price of 1 wei without it.
/// After a failure, run the same command again with --start-fresh. Each script skips what is done.
contract PreparePool is LaunchScript {
    function run() external {
        execute(loadConfig(), vm.envAddress("DEPLOYER"));
    }

    function execute(Config memory c, address sender) public {
        _checkChain(c);
        IUniswapV3Pool pool = IUniswapV3Pool(c.pool);
        (,,, uint16 active, uint16 next,,) = pool.slot0();
        console.log("Cardinality now:", active, "requested:", next);

        vm.startBroadcast(sender);
        while (next < c.cardinality) {
            uint256 target = uint256(next) + c.cardinalityBatch;
            next = target < c.cardinality ? uint16(target) : c.cardinality;
            pool.increaseObservationCardinalityNext(next);
            console.log("Raise to:", next);
        }
        vm.stopBroadcast();

        (bool ready, string memory reason) = _oracleReady(c);
        if (ready) console.log("The pool is ready. Run Deploy.");
        else console.log("Not ready for Deploy:", reason);
        console.log("Observations that the pool must still write:", _writesNeeded(c));
    }
}
