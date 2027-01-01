// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {Vm} from "forge-std/Vm.sol";

/// @title AuditedCode
/// @notice Gives the creation code of the audited contracts, for scripts and tests.
/// @dev The code is in script/lib/audited/ and each getter checks its pinned hash. So a script does not depend on
/// the build folder, and wrong code reverts before a transaction is made.
/// Morpho and AdaptiveCurveIrm are the bytes that Morpho itself sent to Ethereum, without the constructor argument.
/// Sourcify has them, as an exact match: https://sourcify.dev/server/v2/contract/1/<address>?fields=creationBytecode
/// Tests in test/unit/build/ prove that the source in lib/ builds this code. For Morpho and AdaptiveCurveIrm that is
/// all code that runs. Only the metadata at the end (a hash of comments and settings) is different in our build.
/// test/unit/AuditedCode.t.sol proves that the deployed code is equal to the code on Ethereum and Base, or to
/// the code that the project published.
/// The code has no constructor arguments. Add them with `bytes.concat(code, abi.encode(...))`.
library AuditedCode {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 internal constant MORPHO_HASH = 0x95df1639fba24d9a5c23b5d24693cdbf2126144b499e1d594bee7a22740eb855;
    bytes32 internal constant ADAPTIVE_CURVE_IRM_HASH =
        0x03b9b3be78746d2918e6c6c7c398b4704a085c656cbe8843018c00d962718f9c;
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
