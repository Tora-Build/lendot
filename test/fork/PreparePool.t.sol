// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {LocalDex} from "../base/LocalDex.sol";
import {PreparePool} from "../../script/PreparePool.s.sol";
import {LaunchScript} from "../../script/lib/LaunchScript.sol";
import {VmSafe} from "forge-std/Vm.sol";

contract PreparePoolHarness is PreparePool {
    function writesNeeded(Config memory c) external view returns (uint256) {
        return _writesNeeded(c);
    }

    function ready(Config memory c) external view returns (bool, string memory) {
        return _oracleReady(c);
    }
}

/// @notice PreparePool with the real cardinality of 3,601, on the local DEX. It needs no RPC.
contract PreparePoolTest is LocalDex {
    /// @dev The limit of one transaction after EIP-7825. Not all chains have it.
    uint256 constant TX_GAS_LIMIT = 16_777_216;

    PreparePoolHarness prepare;
    LaunchScript.Config c;

    function setUp() public {
        vm.chainId(505);
        _deployDex();
        _createLivePool(10_000);
        prepare = new PreparePoolHarness();
        c = prepare.loadConfig();
        // The local tokens are mocks and there is no CreateX here. The DEX code is the real code and is checked.
        c.baseHash = BASE.codehash;
        c.createXHash = c.createX.codehash;
    }

    function test_realCardinalityInSafeBatches() public {
        vm.startStateDiffRecording();
        prepare.execute(c, address(this));
        VmSafe.AccountAccess[] memory a = vm.stopAndReturnStateDiff();
        uint256 calls;
        uint256 slots;
        for (uint256 i; i < a.length; ++i) {
            if (a[i].kind != VmSafe.AccountAccessKind.Call || a[i].account != POOL) continue;
            uint256 written;
            for (uint256 j; j < a[i].storageAccesses.length; ++j) {
                if (a[i].storageAccesses[j].isWrite) ++written;
            }
            // 22,100 gas for a new slot, plus the loop. 30% more is what forge adds to a gas limit.
            assertLt((written * 22_600 + 100_000) * 13 / 10, TX_GAS_LIMIT, "gas of one batch");
            if (written > 0) ++calls;
            slots += written;
        }
        assertEq(calls, 8, "batches");
        assertGe(slots, 3600, "slots");
        (,,,, uint16 next,,) = pool.slot0();
        assertEq(next, 3601);
    }

    function test_runAgainDoesNothing() public {
        prepare.execute(c, address(this));
        vm.recordLogs();
        prepare.execute(c, address(this));
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_continuesFromAnyValue() public {
        pool.increaseObservationCardinalityNext(1234);
        prepare.execute(c, address(this));
        (,,,, uint16 next,,) = pool.slot0();
        assertEq(next, 3601);
    }

    /// The pool can already have more than we need. The script must not try to lower it.
    function test_moreIsFine() public {
        pool.increaseObservationCardinalityNext(4000);
        vm.recordLogs();
        prepare.execute(c, address(this));
        assertEq(vm.getRecordedLogs().length, 0);
    }

    /// With no write in between, one write is enough.
    function test_oneWriteIsEnough() public {
        prepare.execute(c, address(this));
        assertEq(_writesUntilReady(), 1);
    }

    /// The pool writes after the first batch. Then it is at the start of 501 slots and must fill all of them first.
    function test_writeBetweenTwoBatches() public {
        pool.increaseObservationCardinalityNext(501);
        _advance(2);
        _writeObservation(pool);
        prepare.execute(c, address(this));
        assertEq(_writesUntilReady(), 500);
    }

    /// The worst case. Anyone can cause it for about 80 million gas.
    function test_writeAfterSomebodyRaisedTo3600() public {
        pool.increaseObservationCardinalityNext(3600);
        _advance(2);
        _writeObservation(pool);
        prepare.execute(c, address(this));
        assertEq(_writesUntilReady(), 3599);
    }

    /// @dev The number from the script must be the number that the real pool needs.
    function _writesUntilReady() private returns (uint256 writes) {
        uint256 expected = prepare.writesNeeded(c);
        (bool ok, string memory reason) = prepare.ready(c);
        assertFalse(ok);
        assertTrue(vm.contains(reason, string.concat("must write ", vm.toString(expected), " more")), reason);
        while (prepare.writesNeeded(c) > 0) {
            _advance(2);
            _writeObservation(pool);
            ++writes;
        }
        (,,, uint16 active,,,) = pool.slot0();
        assertEq(active, 3601);
        assertEq(writes, expected, "the script tells the right number");
    }
}
