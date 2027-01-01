// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {LendingBase} from "../base/LendingBase.sol";
import {MarketParams, Market, Id} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {MorphoTwapOracle} from "../../src/MorphoTwapOracle.sol";

interface IRateAtTarget {
    function rateAtTarget(Id id) external view returns (int256);
}

/// @notice The same tests run on both markets.
abstract contract MarketTest is LendingBase {
    using MarketParamsLib for MarketParams;

    MarketParams internal m;
    /// @dev Direction of the pool tick when the collateral loses value.
    int24 internal down;
    uint256 internal constant LIF = uint256(1e36) / 0.8875e18;

    uint256 internal supplied;
    uint256 internal collateral;

    /// @dev Puts in the supply and the collateral. There is no loan yet.
    function _start() internal {
        // Collateral worth about 100,000 QUOTE, supply worth about 100,000 QUOTE.
        collateral = m.collateralToken == QUOTE ? 100_000e18 : 2_600_000e18;
        supplied = m.loanToken == QUOTE ? 100_000e18 : 2_600_000e18;
        _supply(m, lender, supplied);
        _collateral(m, borrower, collateral);
    }

    function _market() internal view returns (Market memory) {
        return morpho.market(m.id());
    }

    /// @dev Moves the pool and waits until the TWAP is equal to the new price.
    function _moveCollateralPrice(int24 ticks) internal {
        _moveTo(pool, _tick(pool) + ticks);
        _advance(WINDOW);
    }

    function test_supplyAndWithdraw() public {
        assertEq(_balanceOf(m.loanToken, address(morpho)), supplied);
        vm.prank(lender);
        morpho.withdraw(m, supplied, 0, lender, lender);
        assertEq(_balanceOf(m.loanToken, lender), supplied);
        assertEq(_market().totalSupplyAssets, 0);
    }

    function test_borrowUpToLltvAndNotMore() public {
        uint256 max = _maxBorrow(m, collateral);
        vm.prank(borrower);
        vm.expectRevert(bytes("insufficient collateral"));
        morpho.borrow(m, max + 2, 0, borrower, borrower);
        _borrow(m, borrower, max);
        assertEq(_balanceOf(m.loanToken, borrower), max);
        vm.prank(borrower);
        vm.expectRevert(bytes("insufficient collateral"));
        morpho.withdrawCollateral(m, collateral / 1000, borrower, borrower);
    }

    function test_accrueRepayWithdraw() public {
        uint256 borrowed = _maxBorrow(m, collateral) / 2;
        _borrow(m, borrower, borrowed);
        // Morpho starts a new market at a rate at target of 4% a year.
        assertEq(uint256(IRateAtTarget(irm).rateAtTarget(m.id())), uint256(0.04 ether) / 365 days);
        _advance(30 days);
        morpho.accrueInterest(m);

        uint256 debt = _debt(m, borrower);
        assertGt(debt, borrowed);
        _fund(m.loanToken, borrower, debt);
        uint256 shares = morpho.position(m.id(), borrower).borrowShares;
        vm.startPrank(borrower);
        morpho.repay(m, 0, shares, borrower, "");
        morpho.withdrawCollateral(m, collateral, borrower, borrower);
        vm.stopPrank();
        assertEq(_market().totalBorrowAssets, 0);
        assertEq(_balanceOf(m.collateralToken, borrower), collateral);

        // The lender gets 90% of the interest and the owner 10%. Both can withdraw.
        uint256 interest = debt - borrowed;
        _withdrawAll(lender);
        _withdrawAll(owner);
        assertApproxEqRel(_balanceOf(m.loanToken, lender) - supplied, interest * 9 / 10, 1e9);
        assertApproxEqRel(_balanceOf(m.loanToken, owner), interest / 10, 1e9);
        assertLe(_balanceOf(m.loanToken, address(morpho)), 2);
    }

    function test_healthyLoanCannotBeLiquidated() public {
        _borrow(m, borrower, _maxBorrow(m, collateral));
        _fund(m.loanToken, liquidator, supplied);
        vm.prank(liquidator);
        vm.expectRevert(bytes("position is healthy"));
        morpho.liquidate(m, borrower, 1e18, 0, "");
    }

    /// The collateral loses 20%. A liquidator repays the full loan and gets about 10% on top. No loss for the lender.
    function test_liquidate() public {
        uint256 borrowed = _maxBorrow(m, collateral);
        _borrow(m, borrower, borrowed);
        _moveCollateralPrice(down * 2232);
        morpho.accrueInterest(m);
        uint256 supplyBefore = _market().totalSupplyAssets;
        uint256 debt = _debt(m, borrower);
        uint256 shares = morpho.position(m.id(), borrower).borrowShares;

        _fund(m.loanToken, liquidator, debt);
        vm.prank(liquidator);
        (uint256 seized, uint256 repaid) = morpho.liquidate(m, borrower, 0, shares, "");

        assertEq(repaid, debt);
        assertApproxEqRel(seized * _price(m) / 1e36, debt * LIF / 1e18, 1e9);
        assertEq(morpho.position(m.id(), borrower).borrowShares, 0);
        assertEq(morpho.position(m.id(), borrower).collateral, collateral - seized);
        assertEq(_market().totalSupplyAssets, supplyBefore);
    }

    /// The collateral loses 70%, more than an LLTV of 62.5% can cover. The lenders take the loss at once.
    function test_badDebt() public {
        _borrow(m, borrower, _maxBorrow(m, collateral));
        _moveCollateralPrice(down * 12_040);
        morpho.accrueInterest(m);
        uint256 supplyBefore = _market().totalSupplyAssets;
        uint256 debt = _debt(m, borrower);

        _fund(m.loanToken, liquidator, debt);
        vm.prank(liquidator);
        (, uint256 repaid) = morpho.liquidate(m, borrower, collateral, 0, "");

        assertLt(repaid, debt);
        assertEq(morpho.position(m.id(), borrower).borrowShares, 0);
        assertApproxEqAbs(supplyBefore - _market().totalSupplyAssets, debt - repaid, 1);
        // What is left can be withdrawn in full.
        _withdrawAll(lender);
        _withdrawAll(owner);
        assertLe(_balanceOf(m.loanToken, address(morpho)), 2);
    }

    function test_feeGoesToNewRecipient() public {
        address recipient = makeAddr("new recipient");
        _borrow(m, borrower, _maxBorrow(m, collateral));
        _advance(1 days);
        morpho.accrueInterest(m);
        uint256 old = _supplied(m, owner);
        assertGt(old, 0);
        vm.prank(owner);
        morpho.setFeeRecipient(recipient);
        _advance(1 days);
        morpho.accrueInterest(m);
        assertGt(_supplied(m, recipient), 0);
        // The old fee stays with the old recipient, and earns interest there.
        assertGe(_supplied(m, owner), old);
        _withdrawAll(recipient);
        assertGt(_balanceOf(m.loanToken, recipient), 0);
    }

    function test_ownerCannotMoveUserFunds() public {
        _borrow(m, borrower, _maxBorrow(m, collateral) / 2);
        vm.startPrank(owner);
        vm.expectRevert(bytes("unauthorized"));
        morpho.withdraw(m, 1e18, 0, lender, owner);
        vm.expectRevert(bytes("unauthorized"));
        morpho.borrow(m, 1e18, 0, borrower, owner);
        vm.expectRevert(bytes("unauthorized"));
        morpho.withdrawCollateral(m, 1e18, borrower, owner);
        vm.expectRevert(bytes("position is healthy"));
        morpho.liquidate(m, borrower, 1e18, 0, "");
        vm.expectRevert(bytes("max fee exceeded"));
        morpho.setFee(m, 0.25e18 + 1);
        // All that the owner can do: more IRMs and LLTVs for new markets, the fee, its recipient, and a new owner.
        morpho.enableIrm(address(1));
        morpho.enableLltv(0.5e18);
        morpho.setFee(m, 0.25e18);
        morpho.setFeeRecipient(address(2));
        morpho.setOwner(address(3));
        vm.stopPrank();
        assertEq(_supplied(m, lender), supplied);
        assertEq(morpho.position(m.id(), borrower).collateral, collateral);
        MarketParams memory p = morpho.idToMarketParams(m.id());
        assertEq(keccak256(abi.encode(p)), keccak256(abi.encode(m)));
    }

    /// When the oracle has no answer, the lender and the borrower can still leave.
    function test_oracleFailureStopsOnlyWhatNeedsAPrice() public {
        uint256 borrowed = _maxBorrow(m, collateral) / 2;
        _borrow(m, borrower, borrowed);
        vm.mockCallRevert(m.oracle, abi.encodeCall(MorphoTwapOracle.price, ()), "OLD");
        vm.startPrank(borrower);
        vm.expectRevert();
        morpho.borrow(m, 1e18, 0, borrower, borrower);
        vm.expectRevert();
        morpho.withdrawCollateral(m, 1e18, borrower, borrower);
        vm.expectRevert();
        morpho.liquidate(m, borrower, 1e18, 0, "");
        vm.stopPrank();

        vm.prank(lender);
        morpho.withdraw(m, supplied - borrowed, 0, lender, lender);
        _supply(m, lender, 5e18);
        _fund(m.loanToken, borrower, 1);
        uint256 shares = morpho.position(m.id(), borrower).borrowShares;
        vm.startPrank(borrower);
        morpho.repay(m, 0, shares, borrower, "");
        morpho.withdrawCollateral(m, collateral, borrower, borrower);
        vm.stopPrank();
    }

    function _withdrawAll(address who) internal {
        uint256 shares = morpho.position(m.id(), who).supplyShares;
        vm.prank(who);
        morpho.withdraw(m, 0, shares, who, who);
    }
}

contract BaseCollateralTest is MarketTest {
    function setUp() public {
        _deployLending();
        (m, down) = (marketA, -1);
        _start();
    }
}

contract QuoteCollateralTest is MarketTest {
    function setUp() public {
        _deployLending();
        (m, down) = (marketB, 1);
        _start();
    }
}
