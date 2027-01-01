// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.19;

import {Test} from "forge-std/Test.sol";
import {AdaptiveCurveIrm} from "morpho-blue-irm/src/AdaptiveCurveIrm.sol";
import {AuditedCode} from "../../../script/lib/AuditedCode.sol";

/// @notice The source in lib/ builds the code that the scripts deploy. The scripts use the original bytes from
/// Ethereum, so only the metadata at the end is different.
contract AdaptiveCurveIrmBuildTest is Test {
    function test_adaptiveCurveIrm() public {
        // Both at the same address and with the same argument, so the immutables are equal too.
        uint256 start = vm.snapshotState();
        bytes memory built = _create(type(AdaptiveCurveIrm).creationCode);
        vm.revertToState(start);
        bytes memory original = _create(AuditedCode.adaptiveCurveIrm());
        assertGt(built.length, 1000);
        assertEq(keccak256(built), keccak256(original));
    }

    /// The runtime code without the metadata. Its last two bytes are the length of the metadata.
    function _create(bytes memory code) internal returns (bytes memory runtime) {
        code = bytes.concat(code, abi.encode(address(0xBEEF)));
        address made;
        assembly ("memory-safe") {
            made := create(0, add(code, 32), mload(code))
        }
        runtime = made.code;
        assembly ("memory-safe") {
            let end := add(add(runtime, 32), mload(runtime))
            let tail := add(shr(240, mload(sub(end, 2))), 2)
            mstore(runtime, sub(mload(runtime), tail))
        }
    }
}
