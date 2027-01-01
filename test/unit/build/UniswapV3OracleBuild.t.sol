// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.23;

import {Test} from "forge-std/Test.sol";
import {UniswapV3Oracle} from "euler-price-oracle/adapter/uniswap/UniswapV3Oracle.sol";
import {AuditedCode} from "../../../script/lib/AuditedCode.sol";

/// @notice The source in lib/ builds the exact code that the scripts deploy.
contract UniswapV3OracleBuildTest is Test {
    function test_uniswapV3Oracle() public view {
        assertEq(keccak256(type(UniswapV3Oracle).creationCode), keccak256(AuditedCode.uniswapV3Oracle()));
    }
}
