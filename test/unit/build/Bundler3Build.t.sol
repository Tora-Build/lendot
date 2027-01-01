// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Bundler3} from "bundler3/src/Bundler3.sol";
import {GeneralAdapter1} from "bundler3/src/adapters/GeneralAdapter1.sol";
import {AuditedCode} from "../../../script/lib/AuditedCode.sol";

/// @notice The source in lib/ builds the exact code that the scripts deploy.
contract Bundler3BuildTest is Test {
    function test_bundler3() public view {
        assertEq(keccak256(type(Bundler3).creationCode), keccak256(AuditedCode.bundler3()));
    }

    function test_generalAdapter1() public view {
        assertEq(keccak256(type(GeneralAdapter1).creationCode), keccak256(AuditedCode.generalAdapter1()));
    }
}
