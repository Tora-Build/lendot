// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.28;

import {IMorpho, Id, Market, MarketParams, Position} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {ISwapRouter} from "@uniswap/v3-periphery/contracts/interfaces/ISwapRouter.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {LendingBase} from "../base/LendingBase.sol";
import {MockERC20} from "../base/MockERC20.sol";
import {Liquidator} from "../../src/Liquidator.sol";

contract FixedOracle {
    uint256 public price = 1e36;

    function setPrice(uint256 newPrice) external {
        price = newPrice;
    }
}

/// @notice Calls the liquidator two times inside one external call, so both are in one transaction. Two calls from a
/// test do not prove this: Foundry can run each of them as its own transaction, and then the lock is always empty.
contract TwoCalls {
    function run(Liquidator bot, MarketParams calldata m, address borrower, uint256 shares, uint24 fee) external {
        bot.liquidate(m, borrower, 0, shares, fee, 1);
        bot.liquidate(m, borrower, 0, shares, fee, 1);
    }
}

/// @notice A collateral token that calls the liquidator again when it receives tokens.
contract EvilToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    Liquidator public target;
    MarketParams internal market;
    bytes4 public liquidateError;
    bytes4 public callbackError;

    function arm(Liquidator _target, MarketParams calldata _market) external {
        target = _target;
        market = _market;
    }

    function mint(address to, uint256 value) external {
        balanceOf[to] += value;
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        return true;
    }

    function transfer(address to, uint256 value) external returns (bool) {
        return _move(msg.sender, to, value);
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        allowance[from][msg.sender] -= value;
        return _move(from, to, value);
    }

    function _move(address from, address to, uint256 value) private returns (bool) {
        balanceOf[from] -= value;
        balanceOf[to] += value;
        if (to == address(target)) {
            try target.liquidate(market, address(1), 1, 0, 3000, 0) {
                revert("liquidate reentered");
            } catch (bytes memory e) {
                liquidateError = bytes4(e);
            }
            try target.onMorphoLiquidate(0, "") {
                revert("callback reentered");
            } catch (bytes memory e) {
                callbackError = bytes4(e);
            }
        }
        return true;
    }
}

/// @notice The real SwapRouter code of chain 505 on the local DEX.
abstract contract LiquidatorBase is LendingBase {
    using MarketParamsLib for MarketParams;

    address internal constant ROUTER = 0x9d34Fe7BE11A8aa53B9a305Cf8450011Fe7be3bC;
    Liquidator internal bot;
    address internal recipient = makeAddr("profit recipient");

    function _deployAll(uint256 poolBps) internal {
        _deployDex();
        _createLivePool(poolBps);
        _makeHistory(pool, CARDINALITY, WINDOW);
        _deployMarkets(WINDOW, LLTV);
        bytes memory code = _fixture("505/swap-router.runtime.hex");
        assertEq(keccak256(code), 0x8454bf5c35f6c989c1b6fc566c2f901b1826e2bd857e7d551834ad28cc1946b2);
        vm.etch(ROUTER, code);
        bot = new Liquidator(morpho, ISwapRouter(ROUTER), recipient);
    }

    /// @dev A new loan at the limit.
    function _open(MarketParams memory m, uint256 collateral) internal {
        uint256 max = _maxBorrow(m, collateral);
        _supply(m, lender, max * 2);
        _collateral(m, borrower, collateral);
        _borrow(m, borrower, max);
    }

    /// @dev Moves the price and waits until the TWAP is equal to it.
    function _settleAt(int24 ticks) internal {
        _moveTo(pool, _tick(pool) + ticks);
        _advance(WINDOW);
    }

    function _position(MarketParams memory m) internal view returns (Position memory) {
        return morpho.position(m.id(), borrower);
    }

    function _assertClean(MarketParams memory m) internal view {
        address[2] memory tokens = [m.collateralToken, m.loanToken];
        for (uint256 i; i < 2; ++i) {
            assertEq(_balanceOf(tokens[i], address(bot)), 0, "balance left");
            assertEq(MockERC20(tokens[i]).allowance(address(bot), ROUTER), 0, "router allowance left");
            assertEq(MockERC20(tokens[i]).allowance(address(bot), address(morpho)), 0, "morpho allowance left");
        }
    }
}

/// @notice The same tests run on both markets.
abstract contract LiquidatorMarketTest is LiquidatorBase {
    using MarketParamsLib for MarketParams;

    MarketParams internal m;
    int24 internal down;
    uint256 internal collateral;

    function test_full() public {
        _open(m, collateral);
        _settleAt(down * 2000);
        uint256 debtBefore = _debt(m, borrower);
        uint256 shares = _position(m).borrowShares;

        vm.prank(liquidator);
        (uint256 seized, uint256 repaid, uint256 profit) = bot.liquidate(m, borrower, 0, shares, POOL_FEE, 1);

        assertGe(repaid, debtBefore);
        assertEq(_position(m).borrowShares, 0);
        assertEq(_position(m).collateral, collateral - seized);
        // The bonus is about 12.7%. The pool fee and the price impact take a small part.
        assertGt(profit, repaid * 9 / 100);
        assertLt(profit, repaid * 127 / 1000);
        assertEq(_balanceOf(m.loanToken, recipient), profit);
        assertEq(_balanceOf(m.loanToken, liquidator), 0);
        assertEq(_balanceOf(m.collateralToken, recipient), 0);
        _assertClean(m);
    }

    function test_partialKeepsTheRest() public {
        _open(m, collateral);
        _settleAt(down * 2000);
        uint256 shares = _position(m).borrowShares;
        bot.liquidate(m, borrower, 0, shares / 4, POOL_FEE, 1);
        assertEq(_position(m).borrowShares, shares - shares / 4);
        bot.liquidate(m, borrower, collateral / 100, 0, POOL_FEE, 1);
        assertLt(_position(m).borrowShares, shares - shares / 4);
        _assertClean(m);
    }

    function test_minProfitIsExact() public {
        _open(m, collateral);
        _settleAt(down * 2000);
        uint256 shares = _position(m).borrowShares;
        uint256 snapshot = vm.snapshotState();
        (, uint256 repaid, uint256 profit) = bot.liquidate(m, borrower, 0, shares, POOL_FEE, 0);
        vm.revertToState(snapshot);

        vm.expectRevert(abi.encodeWithSelector(Liquidator.ProfitTooLow.selector, repaid + profit, repaid + profit + 1));
        bot.liquidate(m, borrower, 0, shares, POOL_FEE, profit + 1);
        bot.liquidate(m, borrower, 0, shares, POOL_FEE, profit);
        assertEq(_balanceOf(m.loanToken, recipient), profit);
    }

    /// @dev Just after a crash the TWAP is still high. The sale does not pay the loan back, so nothing happens.
    function test_revertsWhileTwapIsBehind() public {
        _open(m, collateral);
        _moveTo(pool, _tick(pool) + down * 2500);
        _advance(300);
        uint256 shares = _position(m).borrowShares;
        vm.expectPartialRevert(Liquidator.ProfitTooLow.selector);
        bot.liquidate(m, borrower, 0, shares, POOL_FEE, 0);
        assertEq(_position(m).collateral, collateral);
        _assertClean(m);
    }

    function test_healthyPositionReverts() public {
        _open(m, collateral);
        _settleAt(-down * 100);
        vm.expectRevert(bytes("position is healthy"));
        bot.liquidate(m, borrower, 1, 0, POOL_FEE, 0);
    }

    /// @dev Tokens sent here by mistake go to the recipient. They do not count for the minimum profit.
    function test_strayTokensAreSwept() public {
        _open(m, collateral);
        _settleAt(down * 2000);
        MockERC20(m.loanToken).mint(address(bot), 1000e18);
        uint256 shares = _position(m).borrowShares;
        vm.expectPartialRevert(Liquidator.ProfitTooLow.selector);
        bot.liquidate(m, borrower, 0, shares / 1e6, POOL_FEE, 1000e18);
        MockERC20(m.collateralToken).mint(address(bot), 1e18);
        (,, uint256 profit) = bot.liquidate(m, borrower, 0, shares, POOL_FEE, 1);
        assertGt(profit, 1000e18);
        _assertClean(m);
    }

    /// @dev Any size, any price drop: it pays at least the minimum profit or it reverts. It never keeps tokens.
    function testFuzz_neverKeepsTokens(uint256 size, uint256 drop, uint256 wait, uint256 minProfit) public {
        _open(m, collateral);
        drop = bound(drop, 0, 9000);
        // forge-lint: disable-next-line(unsafe-typecast)
        _moveTo(pool, _tick(pool) + down * int24(uint24(drop)));
        _advance(bound(wait, 1, WINDOW));
        size = bound(size, 1, collateral);
        minProfit = bound(minProfit, 0, collateral / 20);
        try bot.liquidate(m, borrower, size, 0, POOL_FEE, minProfit) returns (uint256 seized, uint256, uint256 profit) {
            assertEq(seized, size);
            assertGe(profit, minProfit);
            assertEq(_balanceOf(m.loanToken, recipient), profit);
        } catch {
            assertEq(_position(m).collateral, collateral);
        }
        _assertClean(m);
    }
}

contract LiquidatorBaseCollateralTest is LiquidatorMarketTest {
    function setUp() public {
        _deployAll(10_000);
        m = marketA;
        down = -1;
        collateral = 2_600_000e18;
    }
}

contract LiquidatorQuoteCollateralTest is LiquidatorMarketTest {
    function setUp() public {
        _deployAll(10_000);
        m = marketB;
        // BASE is token0. When the tick rises, QUOTE is worth less BASE.
        down = 1;
        collateral = 100_000e18;
    }
}

contract LiquidatorSpecialTest is LiquidatorBase {
    using MarketParamsLib for MarketParams;

    /// @dev 1% of the live liquidity, so normal positions are large for the pool.
    function setUp() public {
        _deployAll(100);
    }

    function test_constructor() public {
        assertEq(address(bot.MORPHO()), address(morpho));
        assertEq(address(bot.ROUTER()), ROUTER);
        assertEq(bot.RECIPIENT(), recipient);
        vm.expectRevert(Liquidator.ZeroRecipient.selector);
        new Liquidator(morpho, ISwapRouter(ROUTER), address(0));
    }

    /// @dev The pool cannot carry the full position. A smaller part works.
    function test_partialWhenDepthIsShort() public {
        _open(marketA, 10_000_000e18);
        _settleAt(-2000);
        uint256 shares = _position(marketA).borrowShares;
        vm.expectPartialRevert(Liquidator.ProfitTooLow.selector);
        bot.liquidate(marketA, borrower, 0, shares, POOL_FEE, 0);
        (,, uint256 profit) = bot.liquidate(marketA, borrower, 0, shares / 16, POOL_FEE, 1e18);
        assertGe(profit, 1e18);
        assertEq(_position(marketA).borrowShares, shares - shares / 16);
        _assertClean(marketA);
    }

    /// @dev The debt is larger than the collateral. Seizing all collateral closes the position.
    function test_badDebt() public {
        MarketParams memory risky = marketA;
        risky.lltv = 0.77e18;
        vm.prank(owner);
        morpho.enableLltv(risky.lltv);
        morpho.createMarket(risky);
        _open(risky, 100_000e18);
        _settleAt(-5000);
        Market memory before = morpho.market(risky.id());
        uint256 shares = _position(risky).borrowShares;

        // The collateral does not cover the full debt.
        vm.expectRevert();
        bot.liquidate(risky, borrower, 0, shares, POOL_FEE, 0);

        (uint256 seized, uint256 repaid, uint256 profit) = bot.liquidate(risky, borrower, 100_000e18, 0, POOL_FEE, 1);
        assertEq(seized, 100_000e18);
        assertGt(profit, 0);
        assertEq(_position(risky).borrowShares, 0);
        assertEq(_position(risky).collateral, 0);
        assertEq(morpho.market(risky.id()).totalBorrowAssets, 0);
        // The lenders carry the part that the collateral did not cover.
        assertLt(morpho.market(risky.id()).totalSupplyAssets, before.totalSupplyAssets);
        assertLt(repaid, before.totalBorrowAssets);
        _assertClean(risky);
    }

    /// @dev The pool runs out of QUOTE before it buys all the collateral, but the sale still pays the loan.
    /// The rest of the collateral goes to the recipient and the router allowance is removed.
    function test_leftoverCollateralGoesToRecipient() public {
        _open(marketA, 18_000_000e18);
        _settleAt(-7000);
        _moveTo(pool, -29_600);
        _advance(2);
        (uint256 seized,, uint256 profit) = bot.liquidate(marketA, borrower, 15_000_000e18, 0, POOL_FEE, 1);
        uint256 left = _balanceOf(BASE, recipient);
        assertGt(left, 0);
        assertLt(left, seized);
        assertEq(_balanceOf(QUOTE, recipient), profit);
        _assertClean(marketA);
    }

    /// @dev When the pool has nothing left to sell, the router reverts with no reason. The position does not change.
    function test_revertsWhenPoolIsEmpty() public {
        _open(marketB, 1000e18);
        _settleAt(5000);
        assertEq(pool.liquidity(), 0);
        uint256 shares = _position(marketB).borrowShares;
        vm.expectRevert(bytes(""));
        bot.liquidate(marketB, borrower, 0, shares / 10, POOL_FEE, 0);
        _assertClean(marketB);
    }

    function test_callbackOnlyFromMorphoDuringACall() public {
        bytes memory data = abi.encode(BASE, QUOTE, POOL_FEE, uint256(0));
        vm.expectRevert(Liquidator.UnexpectedCallback.selector);
        bot.onMorphoLiquidate(0, data);
        vm.prank(address(morpho));
        vm.expectRevert(Liquidator.UnexpectedCallback.selector);
        bot.onMorphoLiquidate(0, data);
    }

    /// @dev A market with a hostile token cannot enter the liquidator a second time.
    function test_reentrancy() public {
        EvilToken evil = new EvilToken();
        FixedOracle oracle = new FixedOracle();
        MarketParams memory m = MarketParams(QUOTE, address(evil), address(oracle), irm, LLTV);
        morpho.createMarket(m);
        IUniswapV3Pool p = _createPool(QUOTE, address(evil), 2 ** 96);
        actor.mint(p, MIN_USABLE_TICK, MAX_USABLE_TICK, 1e24);

        _supply(m, lender, 1000e18);
        evil.mint(borrower, 1000e18);
        vm.startPrank(borrower);
        evil.approve(address(morpho), 1000e18);
        morpho.supplyCollateral(m, 1000e18, borrower, "");
        morpho.borrow(m, 625e18, 0, borrower, borrower);
        vm.stopPrank();
        oracle.setPrice(0.9e36);

        evil.arm(bot, m);
        bot.liquidate(m, borrower, 0, _position(m).borrowShares, POOL_FEE, 1);
        assertEq(evil.liquidateError(), Liquidator.Reentered.selector);
        assertEq(evil.callbackError(), Liquidator.UnexpectedCallback.selector);
        assertGt(_balanceOf(QUOTE, recipient), 0);
    }

    /// @dev Two calls in one transaction work, because the lock is released.
    function test_twoCallsInOneTransaction() public {
        _open(marketA, 100_000e18);
        _settleAt(-3000);
        uint256 shares = _position(marketA).borrowShares;
        new TwoCalls().run(bot, marketA, borrower, shares / 10, POOL_FEE);
        assertEq(_position(marketA).borrowShares, shares - shares / 10 * 2);
        _assertClean(marketA);
    }
}
