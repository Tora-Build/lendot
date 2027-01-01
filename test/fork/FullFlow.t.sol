// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IOracle} from "morpho-blue/src/interfaces/IOracle.sol";
import {ErrorsLib} from "morpho-blue/src/libraries/ErrorsLib.sol";
import {IBundler3, Call} from "bundler3/src/interfaces/IBundler3.sol";
import {GeneralAdapter1} from "bundler3/src/adapters/GeneralAdapter1.sol";
import {ForkBase} from "./ForkBase.sol";
import {DeployLiquidator} from "../../script/DeployLiquidator.s.sol";
import {Liquidator} from "../../src/Liquidator.sol";

/// @notice The full launch on a fork: prepare, wait, deploy, configure, hand over, lend, borrow, liquidate.
contract FullFlowTest is ForkBase {
    address internal lender = makeAddr("lender");
    address internal borrower = makeAddr("borrower");
    address internal liquidator = makeAddr("liquidator");
    address internal profitTo = makeAddr("profit");

    /// Market 0: BASE collateral, QUOTE loan. BASE falls, because the trader sells BASE.
    function test_fullFlow_baseCollateral() public {
        _run(0, 1_000_000e18, 50_000e18, 200_000_000e18);
    }

    /// Market 1: QUOTE collateral, BASE loan. BASE rises, because the trader sells QUOTE.
    function test_fullFlow_quoteCollateral() public {
        _run(1, 50_000e18, 2_000_000e18, 8_000_000e18);
    }

    function _run(uint256 i, uint256 collateral, uint256 supply, uint256 tradeSize) private {
        _all();
        assertEq(morpho.owner(), multisig, "owner");
        assertEq(morpho.feeRecipient(), multisig, "fee recipient");
        (uint256 fails,) = _health(multisig);
        assertEq(fails, 0, "healthy after launch");
        Liquidator bot = Liquidator(new DeployLiquidator().execute(c, deployer, profitTo));

        _supply(i, lender, supply);
        uint256 loan = _borrow(i, borrower, collateral, 99);
        assertEq(IERC20(m[i].loanToken).balanceOf(borrower), loan, "the borrower has the loan");

        // More than the limit is refused.
        vm.prank(borrower);
        vm.expectRevert(bytes(ErrorsLib.INSUFFICIENT_COLLATERAL));
        morpho.borrow(m[i], loan / 50, 0, borrower, borrower);

        // A healthy position cannot be liquidated.
        _give(m[i].loanToken, liquidator, loan * 2);
        vm.startPrank(liquidator);
        IERC20(m[i].loanToken).approve(address(morpho), type(uint256).max);
        vm.expectRevert(bytes(ErrorsLib.HEALTHY_POSITION));
        morpho.liquidate(m[i], borrower, collateral / 10, 0, "");
        vm.stopPrank();

        // A real trade moves the pool. The TWAP follows over the window.
        uint256 before = IOracle(m[i].oracle).price();
        _trade(m[i].collateralToken, tradeSize);
        assertEq(IOracle(m[i].oracle).price(), before, "a trade has no effect in its own block");
        _advance(c.twapWindow);
        uint256 price = IOracle(m[i].oracle).price();
        assertLt(price, before * 95 / 100, "the collateral lost value");

        // A small part by hand with own money, the rest by the liquidator contract with no money.
        // The part is small, because a large one makes the position healthy again.
        uint256 shares = _position(i, borrower).borrowShares;
        vm.prank(liquidator);
        (uint256 seized, uint256 repaid) = morpho.liquidate(m[i], borrower, 0, shares / 50, "");
        assertEq(IERC20(m[i].collateralToken).balanceOf(liquidator), seized, "seized");
        // The bonus at 62.5% LLTV is 1 / (1 - 0.3 x 0.375) - 1, about 12.7%.
        assertApproxEqRel(seized * price / 1e36, repaid * 10000 / 8875, 1e12, "bonus");

        shares = _position(i, borrower).borrowShares;
        (,, uint256 profit) = bot.liquidate(m[i], borrower, 0, shares, c.poolFee, 1);
        assertGt(profit, 0, "the liquidator contract earns");
        assertEq(IERC20(m[i].loanToken).balanceOf(profitTo), profit, "profit goes to the recipient");
        assertEq(_position(i, borrower).borrowShares, 0, "no debt");
        assertGt(_position(i, borrower).collateral, 0, "the borrower keeps the rest");

        // The protocol fee is in the multisig, and the multisig can take it out.
        uint256 feeShares = _position(i, multisig).supplyShares;
        assertGt(feeShares, 0, "fee shares");
        vm.prank(multisig);
        (uint256 feeAssets,) = morpho.withdraw(m[i], 0, feeShares, multisig, multisig);
        assertGt(feeAssets, 0, "fee assets");

        // The lender leaves with everything and a profit.
        uint256 lenderShares = _position(i, lender).supplyShares;
        vm.prank(lender);
        (uint256 out,) = morpho.withdraw(m[i], 0, lenderShares, lender, lender);
        assertGt(out, supply, "the lender earned interest");
    }

    /// Each script a second time, after the launch: no change and no transaction.
    function test_runAgain() public {
        _all();
        address bot = new DeployLiquidator().execute(c, deployer, profitTo);
        address firstMorpho = d.morpho;
        uint256 dead0 = _position(0, address(0xdEaD)).supplyShares;
        uint64 nonce = vm.getNonce(deployer);

        vm.recordLogs();
        prepare.execute(c, deployer);
        _deploy(false);
        _configure();
        _handover();
        assertEq(new DeployLiquidator().execute(c, deployer, profitTo), bot);

        assertEq(vm.getRecordedLogs().length, 0, "no event");
        assertEq(vm.getNonce(deployer), nonce, "no transaction");
        assertEq(d.morpho, firstMorpho);
        assertEq(_position(0, address(0xdEaD)).supplyShares, dead0);
        assertEq(morpho.owner(), multisig);
    }

    /// Bundler3 with the real wrapped token: wrap native coins, deposit and borrow in one transaction.
    function test_bundler() public {
        _prepare();
        _deploy(true);
        _configure();
        _handover();
        _supply(0, lender, 10_000e18);

        GeneralAdapter1 adapter = GeneralAdapter1(payable(d.generalAdapter1));
        assertEq(address(adapter.MORPHO()), d.morpho);
        uint256 amount = 100_000e18;
        uint256 loan = 1000e18;
        Call[] memory calls = new Call[](4);
        calls[0] = Call(address(adapter), "", amount, false, 0);
        calls[1] = Call(address(adapter), abi.encodeCall(adapter.wrapNative, (amount, address(adapter))), 0, false, 0);
        calls[2] = Call(
            address(adapter),
            abi.encodeWithSelector(adapter.morphoSupplyCollateral.selector, m[0], amount, borrower, ""),
            0,
            false,
            0
        );
        calls[3] = Call(
            address(adapter),
            abi.encodeWithSelector(adapter.morphoBorrow.selector, m[0], loan, 0, 0, borrower),
            0,
            false,
            0
        );

        vm.deal(borrower, amount);
        vm.startPrank(borrower);
        morpho.setAuthorization(address(adapter), true);
        IBundler3(d.bundler3).multicall{value: amount}(calls);
        vm.stopPrank();
        assertEq(IERC20(c.quote).balanceOf(borrower), loan);
        assertEq(_position(0, borrower).collateral, amount);

        // Another account cannot use the authorization of the borrower. The adapter acts only for its caller.
        Call[] memory steal = new Call[](1);
        steal[0] = calls[3];
        vm.prank(trader);
        vm.expectRevert(bytes(ErrorsLib.UNAUTHORIZED));
        IBundler3(d.bundler3).multicall(steal);
    }
}
