// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.19;

import {Test} from "forge-std/Test.sol";
import {Morpho} from "morpho-blue/src/Morpho.sol";
import {AuditedCode} from "../../../script/lib/AuditedCode.sol";

/// @notice The source in lib/ builds the exact code that the scripts deploy.
contract MorphoBuildTest is Test {
    function test_morpho() public view {
        assertEq(keccak256(type(Morpho).creationCode), keccak256(AuditedCode.morpho()));
    }
}
