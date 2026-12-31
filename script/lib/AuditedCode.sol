// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {Vm} from "forge-std/Vm.sol";

/// @title AuditedCode
/// @notice Gives the creation code of the audited contracts, for scripts and tests.
/// @dev The code is in script/lib/audited/ and each getter checks its pinned hash. So a script does not depend on
/// the build folder, and wrong code reverts before a transaction is made.
/// Tests in test/unit/build/ prove that this repository builds exactly this code from lib/.
/// test/unit/AuditedCode.t.sol proves that the deployed code is equal to the code on Ethereum and Base, or to
/// the code that the project published.
/// The code has no constructor arguments. Add them with `bytes.concat(code, abi.encode(...))`.
library AuditedCode {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 internal constant MORPHO_HASH = 0xdcb9e02b20ae51a00b431973f1d683fdbcb9d4bc2fa7af31ba291a53960420f0;
    bytes32 internal constant ADAPTIVE_CURVE_IRM_HASH =
        0x2cf8bdde7b7e21d446e25f763d28b019a2cbf0dab17e2456b4e0b44433464d1f;
    bytes32 internal constant UNISWAP_V3_ORACLE_HASH =
        0x816d5031b16fee6bd2d0e899718e7cd84acb5eea4f7f56a6fc653bdd272cb55f;
    bytes32 internal constant BUNDLER3_HASH = 0xc991bab32be0493b3d7e80c33656b6bf10e0c5745f5f3101c50f775d143e06ed;
    bytes32 internal constant GENERAL_ADAPTER1_HASH =
        0x57841c25f557e503ddab3512824b7a196a86744302c168d2e6afe76a84ebe05e;

    error UnexpectedCreationCode(string name, bytes32 expected, bytes32 actual);

    /// @notice Morpho Blue. Constructor: (address owner).
    function morpho() internal view returns (bytes memory) {
        return _get("Morpho", MORPHO_HASH);
    }

    /// @notice AdaptiveCurveIrm v1.0.0. Constructor: (address morpho).
    function adaptiveCurveIrm() internal view returns (bytes memory) {
        return _get("AdaptiveCurveIrm", ADAPTIVE_CURVE_IRM_HASH);
    }

    /// @notice Euler UniswapV3Oracle.
    /// Constructor: (address tokenA, address tokenB, uint24 fee, uint32 twapWindow, address factory).
    function uniswapV3Oracle() internal view returns (bytes memory) {
        return _get("UniswapV3Oracle", UNISWAP_V3_ORACLE_HASH);
    }

    /// @notice Bundler3. No constructor arguments.
    function bundler3() internal view returns (bytes memory) {
        return _get("Bundler3", BUNDLER3_HASH);
    }

    /// @notice GeneralAdapter1. Constructor: (address bundler3, address morpho, address wrappedNative).
    function generalAdapter1() internal view returns (bytes memory) {
        return _get("GeneralAdapter1", GENERAL_ADAPTER1_HASH);
    }

    function _get(string memory name, bytes32 expected) private view returns (bytes memory code) {
        code = VM.parseBytes(VM.readFile(string.concat("script/lib/audited/", name, ".creation.hex")));
        if (keccak256(code) != expected) revert UnexpectedCreationCode(name, expected, keccak256(code));
    }
}
