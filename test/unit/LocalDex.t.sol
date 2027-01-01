// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {LocalDex, IUniswapV3Pool} from "../base/LocalDex.sol";
import {MockERC20} from "../base/MockERC20.sol";

contract LocalDexTest is LocalDex {
    function setUp() public {
        _deployDex();
        _createLivePool(10_000);
    }

    /// The factory made from the explorer's creation code is byte for byte the factory on chain 505.
    function test_factoryRuntimeEqualsChain() public view {
        assertEq(FACTORY.code, _fixture("505/v3-factory.runtime.hex"));
    }

    /// The factory puts the pool at the real address, with the same code as on chain 505, immutables included.
    function test_poolAddressAndRuntimeEqualChain() public view {
        assertEq(factory.getPool(BASE, QUOTE, POOL_FEE), POOL);
        assertEq(POOL.code, _fixture("505/v3-pool.runtime.hex"));
    }

    /// The local pool holds what the live pool holds. The live pool also has unclaimed fees, so it holds a bit more.
    function test_liveShape() public view {
        string memory json = vm.readFile("test/fixtures/505/v3-pool.json");
        assertEq(pool.liquidity(), vm.parseJsonUint(json, ".liquidity"));
        assertEq(int256(_tick(pool)), vm.parseJsonInt(json, ".tick"));
        assertApproxEqRel(_balance(BASE, POOL), vm.parseJsonUint(json, ".balance0"), 0.01e18);
        assertApproxEqRel(_balance(QUOTE, POOL), vm.parseJsonUint(json, ".balance1"), 0.01e18);
    }

    function test_swapBothWays() public {
        (int256 in0, int256 out1) = actor.swap(pool, true, 1000e18, _limitAt(-50_000));
        assertEq(in0, 1000e18);
        assertApproxEqRel(uint256(-out1), 38.2e18, 0.01e18);
        (int256 out0, int256 in1) = actor.swap(pool, false, 38e18, _limitAt(-10_000));
        assertEq(in1, 38e18);
        assertApproxEqRel(uint256(-out0), 990e18, 0.01e18);
    }

    /// As on chain today: one stored observation, so there is no history right after a write.
    function test_cardinalityOneHasNoHistory() public {
        _advance(3600);
        _writeObservation(pool);
        _advance(299);
        uint32[] memory ago = new uint32[](1);
        ago[0] = 300;
        vm.expectRevert(bytes("OLD"));
        pool.observe(ago);
    }

    /// More capacity does nothing until the pool writes, and a swap inside one tick does not write.
    function test_capacityStartsAtTheNextWrite() public {
        pool.increaseObservationCardinalityNext(10);
        _advance(2);
        actor.swap(pool, true, 1e18, _limitAt(-50_000));
        assertEq(_cardinality(), 1);
        _writeObservation(pool);
        assertEq(_cardinality(), 10);
    }

    /// The pool writes at most one observation per timestamp. Blocks with the same timestamp add nothing.
    function test_oneObservationPerTimestamp() public {
        _makeHistory(pool, 10, 10);
        _writeObservation(pool);
        uint16 a = _index();
        _writeObservation(pool);
        assertEq(_index(), a);
        _advance(1);
        _writeObservation(pool);
        assertEq(_index(), a + 1);
    }

    /// With capacity = window + 1 the history always covers the window, also with a write in every second.
    function test_windowPlusOneIsAlwaysEnough() public {
        uint16 window = 300;
        _makeHistory(pool, window + 1, window);
        uint32[] memory ago = new uint32[](1);
        ago[0] = window;
        for (uint256 i; i < 2 * uint256(window) + 5; ++i) {
            _writeObservation(pool);
            pool.observe(ago);
            _advance(1);
        }
        // One slot less is not enough.
        IUniswapV3Pool other = _createPool(QUOTE, address(new MockERC20("X", 18)), 2 ** 96);
        _makeHistory(other, window, window);
        for (uint256 i; i < window; ++i) {
            _writeObservation(other);
            if (i + 1 < window) _advance(1);
        }
        vm.expectRevert(bytes("OLD"));
        other.observe(ago);
    }

    function _index() private view returns (uint16 index) {
        (,, index,,,,) = pool.slot0();
    }

    function _cardinality() private view returns (uint16 cardinality) {
        (,,, cardinality,,,) = pool.slot0();
    }

    function _balance(address token, address who) private view returns (uint256 b) {
        (, bytes memory r) = token.staticcall(abi.encodeWithSignature("balanceOf(address)", who));
        b = abi.decode(r, (uint256));
    }
}
