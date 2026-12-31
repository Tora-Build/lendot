// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.19;

import {Test} from "forge-std/Test.sol";
import {AdaptiveCurveIrm} from "morpho-blue-irm/src/AdaptiveCurveIrm.sol";
import {AuditedCode} from "../../../script/lib/AuditedCode.sol";

/// @notice The source in lib/ builds the exact code that the scripts deploy.
contract AdaptiveCurveIrmBuildTest is Test {
    function test_adaptiveCurveIrm() public view {
        assertEq(keccak256(type(AdaptiveCurveIrm).creationCode), keccak256(AuditedCode.adaptiveCurveIrm()));
    }
}
