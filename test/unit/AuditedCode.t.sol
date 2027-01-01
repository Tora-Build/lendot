// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {LocalDex} from "../base/LocalDex.sol";
import {AuditedCode} from "../../script/lib/AuditedCode.sol";

/// @notice The code that we deploy is the audited code. For the contracts of Morpho every byte must be equal, except
/// the immutables, and each immutable must have the value that we expect on both sides. For the Euler oracle the
/// metadata at the end (a hash of comments and paths) may differ too.
contract AuditedCodeTest is LocalDex {
    address constant MORPHO_ETHEREUM = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;

    function test_morphoEqualsEthereum() public {
        bytes memory ours = _create(AuditedCode.morpho(), abi.encode(address(this))).code;
        address morpho = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) - 1);
        bytes memory theirs = _fixture("morpho-ethereum.runtime.hex");
        _zero(ours, theirs, _domain(block.chainid, morpho), _domain(1, MORPHO_ETHEREUM));
        assertEq(keccak256(ours), keccak256(theirs), "every byte");
    }

    function test_irmEqualsEthereum() public {
        address morpho = makeAddr("morpho");
        bytes memory ours = _create(AuditedCode.adaptiveCurveIrm(), abi.encode(morpho)).code;
        bytes memory theirs = _fixture("adaptive-curve-irm-ethereum.runtime.hex");
        _zero(ours, theirs, _word(morpho), _word(MORPHO_ETHEREUM));
        assertEq(keccak256(ours), keccak256(theirs), "every byte");
    }

    /// Euler publishes the runtime code in its repository, with zeros for the immutables.
    function test_uniswapV3OracleEqualsEulerRelease() public {
        _deployDex();
        _createLivePool(10_000);
        bytes memory ours =
            _create(AuditedCode.uniswapV3Oracle(), abi.encode(BASE, QUOTE, POOL_FEE, uint32(3600), FACTORY)).code;
        bytes memory theirs = _fixture("uniswap-v3-oracle-euler.runtime.hex");
        assertEq(_zeroOne(ours, _word(BASE)), 3, "tokenA");
        assertEq(_zeroOne(ours, _word(QUOTE)), 3, "tokenB");
        assertEq(_zeroOne(ours, bytes32(uint256(POOL_FEE))), 1, "fee");
        assertEq(_zeroOne(ours, bytes32(uint256(3600))), 4, "window");
        assertEq(_zeroOne(ours, _word(POOL)), 2, "pool");
        _assertSame(ours, theirs);
    }

    /// The multisig fixtures have the hashes that Safe publishes for 1.5.0, in the repository
    /// safe-global/safe-deployments.
    function test_safeFixturesAreGenuine() public view {
        assertEq(
            keccak256(_fixture("safe-1.5.0-SafeL2.runtime.hex")),
            0x180193227186ccb85316c94db1f0d156ed932b14712cfaac78901899178572dc,
            "SafeL2"
        );
        assertEq(
            keccak256(_fixture("safe-1.5.0-SafeProxyFactory.runtime.hex")),
            0x967dae4cda22b0c9ef7f31b010bdc1ceb0af9904b0c3dc060b5302e4c18a4529,
            "SafeProxyFactory"
        );
        assertEq(
            keccak256(_fixture("safe-1.5.0-CompatibilityFallbackHandler.runtime.hex")),
            0x3c6a85bcf7b563daa624b884b4e9a1b9fa5371edde7be945d998071a48f28bbc,
            "CompatibilityFallbackHandler"
        );
    }

    function test_bundler3EqualsEthereum() public {
        bytes memory ours = _create(AuditedCode.bundler3(), "").code;
        bytes memory theirs = _fixture("bundler3-ethereum.runtime.hex");
        assertEq(keccak256(ours), keccak256(theirs), "every byte");
    }

    function test_generalAdapter1EqualsBase() public {
        address morpho = makeAddr("morpho");
        address bundler = makeAddr("bundler3");
        address wrapped = makeAddr("wrapped");
        bytes memory ours = _create(AuditedCode.generalAdapter1(), abi.encode(bundler, morpho, wrapped)).code;
        bytes memory theirs = _fixture("general-adapter1-base.runtime.hex");
        _zero(ours, theirs, _word(bundler), _word(0x6BFd8137e702540E7A42B74178A4a49Ba43920C4));
        _zero(ours, theirs, _word(morpho), _word(MORPHO_ETHEREUM));
        _zero(ours, theirs, _word(wrapped), _word(0x4200000000000000000000000000000000000006));
        assertEq(keccak256(ours), keccak256(theirs), "every byte");
    }

    /// The comparison must fail when one byte of logic changes.
    function test_comparisonSeesAChange() public {
        bytes memory ours = _create(AuditedCode.bundler3(), "").code;
        bytes memory theirs = _fixture("bundler3-ethereum.runtime.hex");
        ours[100] = ours[100] ^ 0x01;
        assertTrue(keccak256(_strip(ours)) != keccak256(_strip(theirs)));
    }

    function _assertSame(bytes memory a, bytes memory b) internal pure {
        _strip(a);
        _strip(b);
        assertGt(a.length, 1000);
        assertEq(a.length, b.length, "length");
        assertEq(keccak256(a), keccak256(b), "runtime code");
    }

    function _zero(bytes memory ours, bytes memory theirs, bytes32 ourValue, bytes32 theirValue) internal pure {
        uint256 n = _zeroOne(ours, ourValue);
        assertGt(n, 0, "immutable not found");
        assertEq(n, _zeroOne(theirs, theirValue), "immutable count");
    }

    /// Sets each 32-byte copy of `value` to zero and gives the number of copies.
    function _zeroOne(bytes memory code, bytes32 value) internal pure returns (uint256 n) {
        for (uint256 i; i + 32 <= code.length; ++i) {
            assembly ("memory-safe") {
                let p := add(add(code, 32), i)
                if eq(mload(p), value) {
                    mstore(p, 0)
                    n := add(n, 1)
                }
            }
        }
    }

    /// The last two bytes give the length of the metadata.
    function _strip(bytes memory c) internal pure returns (bytes memory) {
        uint256 tail = uint256(uint8(c[c.length - 2])) * 256 + uint8(c[c.length - 1]) + 2;
        assembly ("memory-safe") {
            mstore(c, sub(mload(c), tail))
        }
        return c;
    }

    function _domain(uint256 chainId, address morpho) internal pure returns (bytes32) {
        return
            keccak256(abi.encode(keccak256("EIP712Domain(uint256 chainId,address verifyingContract)"), chainId, morpho));
    }

    function _word(address a) internal pure returns (bytes32) {
        return bytes32(uint256(uint160(a)));
    }
}
