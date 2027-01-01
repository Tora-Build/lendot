// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {LocalDex, IUniswapV3Pool} from "../base/LocalDex.sol";
import {MockERC20} from "../base/MockERC20.sol";
import {AuditedCode} from "../../script/lib/AuditedCode.sol";
import {MorphoTwapOracle} from "../../src/MorphoTwapOracle.sol";
import {TickMath} from "@uniswap/v3-core/contracts/libraries/TickMath.sol";

contract ZeroSource {
    function getQuote(uint256, address, address) external pure returns (uint256) {
        return 0;
    }
}

contract MorphoTwapOracleTest is LocalDex {
    uint32 constant WINDOW = 3600;
    uint16 constant CARDINALITY = 3601;

    function setUp() public {
        _deployDex();
    }

    function test_livePoolBothDirections() public {
        _createLivePool(10_000);
        _makeHistory(pool, CARDINALITY, WINDOW);
        address source = _source(pool, WINDOW);
        uint256 a = new MorphoTwapOracle(source, BASE, QUOTE).price();
        uint256 b = new MorphoTwapOracle(source, QUOTE, BASE).price();
        assertApproxEqRel(a, 0.03831e36, 0.001e18, "QUOTE per BASE");
        assertApproxEqRel(b, 26.1e36, 0.001e18, "BASE per QUOTE");
        assertApproxEqRel(a, _refPrice(_tick(pool)), 1e6);
        assertApproxEqRel(b, _refPrice(-_tick(pool)), 1e6);
    }

    /// The mean tick is an independent sum of (tick x seconds), rounded down.
    function testFuzz_twapEqualsIndependentCalculation(int24[4] memory ticks, uint16[4] memory secs, uint32 window)
        public
    {
        window = uint32(bound(window, 300, 7200));
        IUniswapV3Pool p = _widePool(BASE, QUOTE);
        _makeHistory(p, 50, 7200);
        for (uint256 i; i < 4; ++i) {
            ticks[i] = int24(bound(ticks[i], -100_000, 100_000));
            secs[i] = uint16(bound(secs[i], 1, 3000));
            _moveTo(p, ticks[i]);
            // A move down that stops on a tick boundary leaves the pool one tick lower.
            assertApproxEqAbs(_tick(p), ticks[i], 1);
            ticks[i] = _tick(p);
            _advance(secs[i]);
        }
        int256 sum;
        uint256 left = window;
        for (uint256 i = 4; i > 0 && left > 0; --i) {
            uint256 s = secs[i - 1] < left ? secs[i - 1] : left;
            sum += int256(ticks[i - 1]) * int256(s);
            left -= s;
        }
        // Before the first move the tick was 0.
        int256 mean = sum / int256(uint256(window));
        if (sum < 0 && sum % int256(uint256(window)) != 0) mean--;

        address source = _source(p, window);
        assertApproxEqRel(new MorphoTwapOracle(source, BASE, QUOTE).price(), _refPrice(mean), 1e6);
        assertApproxEqRel(new MorphoTwapOracle(source, QUOTE, BASE).price(), _refPrice(-mean), 1e6);
    }

    /// price(A in B) x price(B in A) = 1, and rounding is never above 1.
    function testFuzz_inverse(int24 tick) public {
        tick = int24(bound(tick, -300_000, 300_000));
        IUniswapV3Pool p = _widePool(BASE, QUOTE);
        _moveTo(p, tick);
        _makeHistory(p, 10, 300);
        address source = _source(p, 300);
        uint256 a = new MorphoTwapOracle(source, BASE, QUOTE).price();
        uint256 b = new MorphoTwapOracle(source, QUOTE, BASE).price();
        assertLe(a * b, 1e72);
        assertApproxEqRel(a * b, 1e72, 1e3);
    }

    /// Morpho reads: 1e36 x (loan base units) / (collateral base units). One whole token must give the same value.
    function testFuzz_decimals(uint256 seed, int24 human) public {
        uint8 da = seed % 2 == 0 ? 6 : 18;
        uint8 db = seed % 4 < 2 ? 6 : 18;
        // `human` is the tick of the price of 1 whole A in whole B.
        human = int24(bound(human, -80_000, 80_000));
        uint256 valueInB = _valueOfOneWhole(da, db, human);
        assertApproxEqRel(valueInB, _refPrice(human) / 1e18 * 10 ** db / 1e18, db == 6 ? 0.003e18 : 0.0002e18);
    }

    /// Value of one whole A in base units of B, as Morpho computes it, when the pool is at the tick of that price.
    function _valueOfOneWhole(uint8 da, uint8 db, int24 human) private returns (uint256) {
        address a = address(new MockERC20("A", da));
        address b = address(new MockERC20("B", db));
        IUniswapV3Pool p = _widePool(a, b);
        // ln(1e12) / ln(1.0001) = 276,324
        int24 raw = da == db ? human : human + (db > da ? int24(276_324) : int24(-276_324));
        _moveTo(p, p.token0() == a ? raw : -raw);
        _makeHistory(p, 10, 300);
        return 10 ** da * new MorphoTwapOracle(_source(p, 300), a, b).price() / 1e36;
    }

    /// No overflow at the ends of the tick range. The very low price rounds to zero, and the constructor rejects it.
    function test_extremeTicks() public {
        IUniswapV3Pool p = _widePool(BASE, QUOTE);
        _makeHistory(p, 10, 300);
        _moveTo(p, TickMath.MAX_TICK);
        _advance(300);
        address source = _source(p, 300);
        assertEq(int256(_tick(p)), TickMath.MAX_TICK - 1);
        assertApproxEqRel(
            new MorphoTwapOracle(source, BASE, QUOTE).price(), _refPrice(TickMath.MAX_TICK - 1), 1e8, "max"
        );
        vm.expectRevert(MorphoTwapOracle.ZeroPrice.selector);
        new MorphoTwapOracle(source, QUOTE, BASE);

        _moveTo(p, TickMath.MIN_TICK);
        _advance(300);
        assertEq(int256(_tick(p)), TickMath.MIN_TICK);
        assertGt(new MorphoTwapOracle(source, QUOTE, BASE).price(), 3e74);
        vm.expectRevert(MorphoTwapOracle.ZeroPrice.selector);
        new MorphoTwapOracle(source, BASE, QUOTE);
    }

    function test_revertsWhenHistoryIsShort() public {
        _createLivePool(10_000);
        // The first observation is 2 seconds older than the write in _makeHistory.
        _makeHistory(pool, CARDINALITY, WINDOW - 3);
        address source = _source(pool, WINDOW);
        vm.expectRevert(bytes("OLD"));
        new MorphoTwapOracle(source, BASE, QUOTE);
        _advance(1);
        assertGt(new MorphoTwapOracle(source, BASE, QUOTE).price(), 0);
    }

    /// The pool as it is on chain today, with one stored observation: the price stops after each new write.
    function test_cardinalityOneBreaksThePrice() public {
        _createLivePool(10_000);
        _advance(WINDOW);
        MorphoTwapOracle oracle = new MorphoTwapOracle(_source(pool, WINDOW), BASE, QUOTE);
        oracle.price();
        _moveTo(pool, _tick(pool) - 5);
        vm.expectRevert(bytes("OLD"));
        oracle.price();
    }

    /// A move inside the current block has no effect on the price.
    function test_sameBlockMoveHasNoEffect() public {
        _createLivePool(10_000);
        _makeHistory(pool, CARDINALITY, WINDOW);
        MorphoTwapOracle oracle = new MorphoTwapOracle(_source(pool, WINDOW), BASE, QUOTE);
        uint256 before = oracle.price();
        _moveTo(pool, TickMath.MAX_TICK);
        assertEq(oracle.price(), before);
        _moveTo(pool, TickMath.MIN_TICK);
        assertEq(oracle.price(), before);
    }

    function test_constructorRejects() public {
        _createLivePool(10_000);
        _makeHistory(pool, CARDINALITY, WINDOW);
        address source = _source(pool, WINDOW);
        address other = makeAddr("other");

        bytes4 notSupported = bytes4(keccak256("PriceOracle_NotSupported(address,address)"));
        vm.expectRevert(abi.encodeWithSelector(notSupported, BASE, other));
        new MorphoTwapOracle(source, BASE, other);
        vm.expectRevert(abi.encodeWithSelector(notSupported, BASE, BASE));
        new MorphoTwapOracle(source, BASE, BASE);
        vm.expectRevert();
        new MorphoTwapOracle(makeAddr("no code"), BASE, QUOTE);
        address zero = address(new ZeroSource());
        vm.expectRevert(MorphoTwapOracle.ZeroPrice.selector);
        new MorphoTwapOracle(zero, BASE, QUOTE);
    }

    /// The Euler contract rejects a window under 5 minutes and a pool that does not exist.
    function test_sourceRejects() public {
        _createLivePool(10_000);
        bytes memory code = AuditedCode.uniswapV3Oracle();
        assertEq(_tryCreate(code, abi.encode(BASE, QUOTE, POOL_FEE, uint32(299), FACTORY)), address(0));
        assertEq(_tryCreate(code, abi.encode(BASE, QUOTE, uint24(500), WINDOW, FACTORY)), address(0));
        assertTrue(_tryCreate(code, abi.encode(BASE, QUOTE, POOL_FEE, uint32(300), FACTORY)) != address(0));
    }

    function test_gasWithFullHistory() public {
        _createLivePool(10_000);
        _makeHistory(pool, CARDINALITY, WINDOW);
        for (uint256 i; i < CARDINALITY; ++i) {
            _writeObservation(pool);
            _advance(1);
        }
        MorphoTwapOracle oracle = new MorphoTwapOracle(_source(pool, WINDOW), BASE, QUOTE);
        vm.cool(POOL);
        uint256 g = gasleft();
        oracle.price();
        g -= gasleft();
        emit log_named_uint("price() gas, cold pool, 3601 observations", g);
        assertLt(g, 120_000);
    }

    function _widePool(address a, address b) private returns (IUniswapV3Pool p) {
        p = _createPool(a, b, 2 ** 96);
        actor.mint(p, MIN_USABLE_TICK, MAX_USABLE_TICK, 1e18);
    }

    function _source(IUniswapV3Pool p, uint32 window) private returns (address) {
        return _create(AuditedCode.uniswapV3Oracle(), abi.encode(p.token0(), p.token1(), POOL_FEE, window, FACTORY));
    }

    function _tryCreate(bytes memory code, bytes memory args) private returns (address a) {
        bytes memory init = bytes.concat(code, args);
        assembly ("memory-safe") {
            a := create(0, add(init, 32), mload(init))
        }
    }

    /// @dev 1.0001^tick x 1e36, by repeated squaring of a floating point number. It shares no code with TickMath.
    function _refPrice(int256 tick) private pure returns (uint256) {
        uint256 n = uint256(tick < 0 ? -tick : tick);
        // A number is m x 2^e with m in [2^127, 2^128).
        (uint256 rm, int256 re) = _normal(1, 0);
        (uint256 bm, int256 be) = _normal(uint256(10_001 << 200) / 10_000, -200);
        for (; n > 0; n >>= 1) {
            if (n & 1 == 1) (rm, re) = _normal(rm * bm, re + be);
            (bm, be) = _normal(bm * bm, be + be);
        }
        if (tick < 0) (rm, re) = _normal(type(uint256).max / rm, -re - 256);
        (rm, re) = _normal(rm * 1e36, re);
        return re >= 0 ? rm << uint256(re) : rm >> uint256(-re);
    }

    function _normal(uint256 m, int256 e) private pure returns (uint256, int256) {
        while (m >= 1 << 128) (m, e) = (m >> 1, e + 1);
        while (m < 1 << 127) (m, e) = (m << 1, e - 1);
        return (m, e);
    }
}
