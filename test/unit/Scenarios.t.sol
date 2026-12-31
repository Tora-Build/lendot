// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {LendingBase} from "../base/LendingBase.sol";
import {MarketParams} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {TickMath} from "@uniswap/v3-core/contracts/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v3-core/contracts/libraries/FullMath.sol";
import {console} from "forge-std/console.sol";

/// @notice The numbers of the pool in test/fixtures/505, see docs/deployments/. Run with -vv to print them.
/// The pool has the liquidity of block 20,616,484, or a part of it.
contract ScenariosTest is LendingBase {
    using MarketParamsLib for MarketParams;

    int24 start;

    function _pool(uint256 bps) private {
        _deployDex();
        _createLivePool(bps);
        _makeHistory(pool, CARDINALITY, 7200);
        start = _tick(pool);
    }

    /* PRICE MANIPULATION */

    /// The liquidity ends at -61% and at +35%. After that a swap moves the price to the limit of the tick range at
    /// no cost. This measures the money to get there and the cost to go back.
    function test_manipulation_moneyToEmptyThePool() public {
        console.log("liquidity bps | direction | paid (tokens) | cost of the round trip (QUOTE)");
        _emptyPool(10_000, true);
        _emptyPool(1000, true);
        _emptyPool(500, true);
        _emptyPool(10_000, false);
        _emptyPool(1000, false);
        _emptyPool(500, false);
    }

    function _emptyPool(uint256 bps, bool up) private returns (uint256 paid, uint256 cost) {
        uint256 id = vm.snapshotState();
        _pool(bps);
        (uint160 sqrtStart,,,,,,) = pool.slot0();
        (int256 a0, int256 a1) = _moveTo(pool, up ? TickMath.MAX_TICK : TickMath.MIN_TICK);
        paid = uint256(up ? a1 : a0);
        (int256 b0, int256 b1) = actor.swap(pool, up, type(int256).max, sqrtStart);
        cost = uint256(a1 + b1) + _value(uint256(a0 + b0));
        console.log(bps, up ? "up, pay QUOTE" : "down, pay BASE", paid / 1e18, cost / 1e18);
        vm.revertToState(id);
        assertGt(paid, 0);
        // Two times the 0.3% fee on the volume, in QUOTE.
        uint256 volume = up ? paid : _value(paid);
        assertLt(cost, volume * 7 / 1000);
    }

    /// Seconds that the price must stay at the limit of the tick range until a loan against the wrong TWAP takes
    /// more than the collateral is worth. This is when TWAP / real price = 1 / LLTV.
    function test_manipulation_secondsAtTheEdge() public {
        console.log("window | LLTV bps | direction | seconds");
        _pool(10_000);
        uint256[3] memory lltvs = [uint256(3850), 6250, 7000];
        for (uint256 w = 1800; w <= 3600; w += 1800) {
            _deployMarkets(uint32(w), LLTV);
            for (uint256 i; i < 3; ++i) {
                uint256 up = _secondsToBreak(marketA, lltvs[i], TickMath.MAX_TICK);
                uint256 dn = _secondsToBreak(marketB, lltvs[i], TickMath.MIN_TICK);
                console.log(w, lltvs[i], "BASE up", up);
                console.log(w, lltvs[i], "BASE down", dn);
                if (w == WINDOW && lltvs[i] == 7000) {
                    assertGe(up, 14);
                    assertGe(dn, 14);
                }
            }
        }
    }

    /// A small full-range position gives the price a cost at every tick. The attacker has `budget` QUOTE.
    function test_manipulation_fullRangePosition() public {
        console.log("full-range value (QUOTE) | budget (QUOTE) | tick reached | seconds to break 70%, 1 h window");
        uint256[4] memory values = [uint256(0), 5000, 50_000, 500_000];
        uint256 last;
        for (uint256 i; i < 4; ++i) {
            uint256 id = vm.snapshotState();
            _pool(10_000);
            _deployMarkets(WINDOW, LLTV);
            if (values[i] > 0) _addFullRange(values[i] * 1e18);
            actor.swap(pool, false, 40_000_000e18, TickMath.MAX_SQRT_RATIO - 1);
            uint256 t = _wait(marketA, 7000, _priceAt(start));
            console.log(values[i], uint256(40_000_000), vm.toString(_tick(pool)), t);
            vm.revertToState(id);
            assertGt(t, last);
            last = t;
        }
        assertGt(last, 100);
    }

    /// The attack on the recommended market, end to end, when nobody trades against it: the lenders lose.
    /// The gain is limited only by the QUOTE in the market. So supply must stay small while one party holds the pool.
    function test_manipulation_attackWorksIfNobodyReacts() public {
        _pool(10_000);
        _deployMarkets(WINDOW, LLTV);
        _supply(marketA, lender, 1_000_000e18);
        (uint160 sqrtStart,,,,,,) = pool.slot0();
        (int256 a0, int256 a1) = _moveTo(pool, TickMath.MAX_TICK);
        _advance(60);
        // Collateral with a real value of 800,000 QUOTE borrows 1,000,000 QUOTE.
        uint256 collateral = FullMath.mulDiv(800_000e18, 1e36, _priceAt(start));
        _collateral(marketA, borrower, collateral);
        _borrow(marketA, borrower, 1_000_000e18);
        (int256 b0, int256 b1) = actor.swap(pool, true, type(int256).max, sqrtStart);
        uint256 cost = uint256(a1 + b1) + _value(uint256(a0 + b0));
        console.log("gain before pool fees (QUOTE)", uint256(200_000));
        console.log("pool fees paid (QUOTE)", cost / 1e18);
        assertGt(200_000e18, cost);
    }

    /// The same attack takes the collateral of safe borrowers. The false price makes a small loan look unsafe, and the
    /// attacker gets the collateral at the false price plus the bonus.
    /// Prints the seconds until the first liquidation, the real value of the collateral for each 100 of repaid loan,
    /// the seconds until all collateral can be taken, and the part of the loan that is repaid then.
    function test_manipulation_liquidatesSafeBorrowers() public {
        console.log("market | loan to value % | first second, value for 100 repaid | all collateral, percent repaid");
        _pool(10_000);
        _deployMarkets(WINDOW, LLTV);
        uint256[4] memory ltvs = [uint256(68), 45, 26, 10];
        for (uint256 i; i < 8; ++i) {
            uint256 id = vm.snapshotState();
            bool useA = i < 4;
            Seized memory r =
                _liquidateSafe(useA ? marketA : marketB, ltvs[i % 4], useA ? TickMath.MIN_TICK : TickMath.MAX_TICK);
            vm.revertToState(id);
            console.log(
                string.concat(useA ? "BASE collateral | " : "QUOTE collateral | ", vm.toString(ltvs[i % 4])),
                string.concat(vm.toString(r.first), " s, ", vm.toString(r.value)),
                string.concat(vm.toString(r.all), " s, ", vm.toString(r.repaidPercent))
            );
            assertGt(r.value, 109, "more than the normal bonus");
            assertLt(r.first, 90, "a low loan to value gives less than 90 seconds");
            assertLt(r.all, 120);
        }
    }

    struct Seized {
        uint256 first;
        uint256 value;
        uint256 all;
        uint256 repaidPercent;
    }

    function _liquidateSafe(MarketParams memory m, uint256 ltv, int24 edge) private returns (Seized memory r) {
        uint256 collateral = 1_000_000e18;
        uint256 real = _price(m);
        uint256 loan = FullMath.mulDiv(collateral, real, 1e36) * ltv / 100;
        _supply(m, lender, loan);
        _collateral(m, borrower, collateral);
        _borrow(m, borrower, loan);
        _fund(m.loanToken, liquidator, loan * 2);
        _moveTo(pool, edge);
        while (r.first == 0) {
            _advance(1);
            ++r.all;
            vm.prank(liquidator);
            try morpho.liquidate(m, borrower, collateral / 1000, 0, "") returns (uint256 seized, uint256 repaid) {
                (r.first, r.value) = (r.all, FullMath.mulDiv(seized, real, 1e36) * 100 / repaid);
            } catch {}
        }
        // Later all the collateral is worth less than the loan and the bonus, at the false price.
        collateral = morpho.position(m.id(), borrower).collateral;
        while (_collateralPays(m, collateral) >= _debt(m, borrower)) {
            _advance(1);
            ++r.all;
        }
        uint256 debt = _debt(m, borrower);
        vm.prank(liquidator);
        (, uint256 paid) = morpho.liquidate(m, borrower, collateral, 0, "");
        assertEq(morpho.position(m.id(), borrower).collateral, 0, "nothing is left");
        r.repaidPercent = paid * 100 / debt;
    }

    function _collateralPays(MarketParams memory m, uint256 collateral) private view returns (uint256) {
        return FullMath.mulDiv(collateral, _price(m), 1e36) * 1e18 / _lif(LLTV);
    }

    /* CRASH AND TWAP LAG */

    struct Result {
        uint256 secondsToLiquidation;
        uint256 badDebtBps;
        int256 drainBps;
    }

    /// The price drops at once and stays there. A loan is at the maximum LTV just before. The liquidator acts when
    /// it earns money at the real price after the 0.3% swap fee. Price impact is not included here.
    function test_crash() public {
        console.log(
            "drop % | window | LLTV bps | seconds to liquidation | bad debt, bps of the loan | stale-price gain, bps"
        );
        _pool(10_000);
        int24[3] memory moves = [int24(-2877), -5109, -6932];
        uint256[3] memory drops = [uint256(25), 40, 50];
        uint256[3] memory lltvs = [uint256(0.385e18), 0.625e18, 0.7e18];
        for (uint256 d; d < 3; ++d) {
            for (uint32 w = 1800; w <= 3600; w += 1800) {
                for (uint256 l; l < 3; ++l) {
                    Result memory r = _crash(moves[d], w, lltvs[l], false);
                    console.log(
                        string.concat(
                            vm.toString(drops[d]), " | ", vm.toString(w), " | ", vm.toString(lltvs[l] / 1e14)
                        ),
                        r.secondsToLiquidation,
                        r.badDebtBps,
                        vm.toString(r.drainBps)
                    );
                    // Bad debt exists only when the drop is larger than 1 - LLTV.
                    bool expected = drops[d] * 1e16 > 1e18 - lltvs[l];
                    assertEq(r.badDebtBps > 0, expected, "bad debt");
                    assertEq(r.drainBps > 0, expected, "stale price");
                    // The other market gives the same result when BASE goes up by the same factor.
                    Result memory b = _crash(-moves[d], w, lltvs[l], true);
                    // The TWAP moves by |move| x 30 / window ticks (about 1 bps each) between two checks.
                    uint256 step = uint256(int256(-moves[d])) * 30 / w;
                    assertApproxEqAbs(b.badDebtBps, r.badDebtBps, step + 15);
                    assertApproxEqAbs(b.secondsToLiquidation, r.secondsToLiquidation, 60);
                    // The price must fall behind by no more than the bonus after the fee: a part of the window.
                    uint256 formula = _formula(uint256(int256(-moves[d])), w, lltvs[l]);
                    assertApproxEqAbs(r.secondsToLiquidation, formula, 30, "time from the formula");
                }
            }
        }
    }

    function _crash(int24 move, uint32 window, uint256 lltv, bool useB) private returns (Result memory r) {
        uint256 id = vm.snapshotState();
        _deployMarkets(window, lltv);
        MarketParams memory m = useB ? marketB : marketA;
        uint256 collateral = useB ? 1000e18 : 26_000e18;
        _supply(m, lender, useB ? 100_000e18 : 10_000e18);
        _collateral(m, borrower, collateral);
        uint256 loan = _maxBorrow(m, collateral);
        _borrow(m, borrower, loan);
        _moveTo(pool, start + move);
        uint256 real = useB ? _priceAt(-(start + move)) : _priceAt(start + move);
        // In the next block a new borrower buys collateral at the real price and borrows at the old TWAP.
        _advance(1);
        r.secondsToLiquidation = 1;
        r.drainBps = int256(_price(m) * lltv / 1e18 * 10_000 / real) - 10_000 - 30;

        uint256 lif = _lif(lltv);
        _fund(m.loanToken, liquidator, 1e30);
        while (r.secondsToLiquidation < 2 * uint256(window)) {
            _advance(30);
            r.secondsToLiquidation += 30;
            morpho.accrueInterest(m);
            uint256 twap = _price(m);
            // Income per unit of collateral: real price less fee. Payment: TWAP / LIF.
            if (real * 997 / 1000 <= twap * 1e18 / lif) continue;
            if (_tryLiquidate(m, collateral)) break;
        }
        assertEq(morpho.position(m.id(), borrower).borrowShares, 0, "liquidated");
        uint256 left = morpho.market(m.id()).totalSupplyAssets;
        uint256 put = useB ? 100_000e18 : 10_000e18;
        r.badDebtBps = left >= put ? 0 : (put - left) * 10_000 / loan;
        vm.revertToState(id);
    }

    /// @dev Window x (move - room) / move. `room` is the bonus after the 0.3% fee, in ticks.
    function _formula(uint256 move, uint256 window, uint256 lltv) private pure returns (uint256) {
        int24 room;
        while (_priceAt(room + 1) <= _lif(lltv) * 1e18 * 997 / 1000) ++room;
        return window * (move - uint256(int256(room))) / move;
    }

    function _tryLiquidate(MarketParams memory m, uint256 collateral) private returns (bool) {
        uint256 shares = morpho.position(m.id(), borrower).borrowShares;
        vm.startPrank(liquidator);
        // First all the debt. If the collateral is too small for that, all the collateral.
        try morpho.liquidate(m, borrower, 0, shares, "") {
            vm.stopPrank();
            return true;
        } catch {}
        try morpho.liquidate(m, borrower, collateral, 0, "") {
            vm.stopPrank();
            return true;
        } catch {}
        vm.stopPrank();
        return false;
    }

    /* DEPTH FOR LIQUIDATIONS */

    /// The largest collateral sale until the last unit sold earns nothing: price = 1 / (LIF x 0.997) of the start.
    function test_liquidationDepth() public {
        console.log("liquidity bps | LLTV bps | market | collateral sold (tokens) | loan tokens received");
        _depths(10_000);
        _depths(1000);
    }

    /// Apart from the test above, because one test has a gas limit.
    function test_liquidationDepth_95PercentRemoved() public {
        _depths(500);
    }

    function _depths(uint256 bps) private {
        _depth(bps, 0.7e18, true);
        _depth(bps, 0.7e18, false);
        _depth(bps, 0.625e18, true);
        _depth(bps, 0.625e18, false);
    }

    function _depth(uint256 bps, uint256 lltv, bool sellBase) private {
        uint256 id = vm.snapshotState();
        _pool(bps);
        int24 room;
        // Largest tick move with 1.0001^room <= LIF x 0.997.
        while (_priceAt(room + 1) <= _lif(lltv) * 1e18 * 997 / 1000) ++room;
        (int256 a0, int256 a1) = _moveTo(pool, sellBase ? start - room : start + room);
        (int256 sold, int256 got) = sellBase ? (a0, -a1) : (a1, -a0);
        console.log(
            string.concat(vm.toString(bps), " | ", vm.toString(lltv / 1e14)),
            sellBase ? "sell BASE" : "sell QUOTE",
            uint256(sold) / 1e18,
            uint256(got) / 1e18
        );
        vm.revertToState(id);
        assertGt(got, 0);
    }

    /// What the pool can still pay for BASE after a crash that went through the pool.
    function test_liquidationDepth_afterCrash() public {
        console.log("drop % | QUOTE left in the pool, all liquidity | with 10% of the liquidity | with 5%");
        int24[3] memory moves = [int24(-3567), -6932, -12_040];
        uint256[3] memory drops = [uint256(30), 50, 70];
        for (uint256 d; d < 3; ++d) {
            uint256[3] memory left;
            for (uint256 i; i < 3; ++i) {
                uint256 id = vm.snapshotState();
                _pool(i == 0 ? 10_000 : i == 1 ? 1000 : 500);
                _moveTo(pool, start + moves[d]);
                (, int256 out) = _moveTo(pool, TickMath.MIN_TICK);
                left[i] = uint256(-out) / 1e18;
                vm.revertToState(id);
            }
            console.log(drops[d], left[0], left[1], left[2]);
            if (drops[d] == 70) assertEq(left[0], 0);
        }
    }

    /* CARDINALITY */

    /// Gas to raise the capacity to 3,601. It fits in two transactions.
    function test_cardinalityGas() public {
        _deployDex();
        _createLivePool(10_000);
        uint256 g = gasleft();
        pool.increaseObservationCardinalityNext(1801);
        uint256 first = g - gasleft();
        g = gasleft();
        pool.increaseObservationCardinalityNext(CARDINALITY);
        uint256 second = g - gasleft();
        console.log("gas 1 to 1801, 1801 to 3601", first, second);
        assertLt(first, 50_000_000);
        assertLt(second, 50_000_000);
    }

    /* HELPERS */

    function _secondsToBreak(MarketParams memory m, uint256 lltvBps, int24 edge) private returns (uint256 t) {
        uint256 id = vm.snapshotState();
        uint256 real = _price(m);
        _moveTo(pool, edge);
        t = _wait(m, lltvBps, real);
        vm.revertToState(id);
    }

    function _wait(MarketParams memory m, uint256 lltvBps, uint256 real) private returns (uint256 t) {
        while (_price(m) * lltvBps / 10_000 <= real) {
            vm.warp(vm.getBlockTimestamp() + 1);
            ++t;
            if (t > 3600) break;
        }
    }

    /// @dev Adds a position over the whole tick range with this total value in QUOTE.
    function _addFullRange(uint256 value) private {
        (uint160 s,,,,,,) = pool.slot0();
        // Each side is worth L x sqrt(price).
        uint128 l = uint128(FullMath.mulDiv(value / 2, 2 ** 96, s));
        (uint256 a0, uint256 a1) = actor.mint(pool, MIN_USABLE_TICK, MAX_USABLE_TICK, l);
        assertApproxEqRel(a1 + _value(a0), value, 0.001e18);
    }

    /// @dev BASE in QUOTE at the start price.
    function _value(uint256 base) private view returns (uint256) {
        return FullMath.mulDiv(base, _priceAt(start), 1e36);
    }

    function _priceAt(int24 tick) private pure returns (uint256) {
        uint256 r = TickMath.getSqrtRatioAtTick(tick);
        return FullMath.mulDiv(FullMath.mulDiv(r, r, 2 ** 64), 1e36, 2 ** 128);
    }

    /// @dev The formula of Morpho: min(1.15, 1 / (1 - 0.3 x (1 - LLTV))).
    function _lif(uint256 lltv) private pure returns (uint256 lif) {
        lif = 1e36 / (1e18 - 0.3e18 * (1e18 - lltv) / 1e18);
        if (lif > 1.15e18) lif = 1.15e18;
    }
}
