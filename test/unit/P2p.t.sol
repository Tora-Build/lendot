// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IMidnight, Market, CollateralParams, Offer} from "midnight/src/interfaces/IMidnight.sol";
import {ISetterRatifier} from "midnight/src/ratifiers/interfaces/ISetterRatifier.sol";
import {HashLib} from "midnight/src/ratifiers/libraries/HashLib.sol";
import {TickLib} from "midnight/src/libraries/TickLib.sol";
import {MockERC20} from "../base/MockERC20.sol";

contract FixedPrice {
    uint256 public price = 1e36;

    function set(uint256 value) external {
        price = value;
    }
}

/// @notice One fixed-rate loan between two people, with the parameters of DeployP2p.s.sol and the unchanged Midnight.
contract P2pTest is Test {
    address constant LENDER = address(0x1E0D);
    address constant BORROWER = address(0xB0B);
    uint256 constant LLTV = 0.625e18;

    IMidnight midnight;
    ISetterRatifier ratifier;
    MockERC20 loan = new MockERC20("USD", 18);
    MockERC20 lock = new MockERC20("COIN", 18);
    FixedPrice oracle = new FixedPrice();
    Market market;

    function setUp() public {
        vm.setEvmVersion("osaka");
        midnight = IMidnight(deployCode("Midnight.sol:Midnight"));
        ratifier = ISetterRatifier(deployCode("SetterRatifier.sol:SetterRatifier", abi.encode(address(midnight))));
        midnight.enableLltv(LLTV);
        midnight.enableLiquidationCursor(0.3e18);
        market.chainId = block.chainid;
        market.midnight = address(midnight);
        market.loanToken = address(loan);
        market.collateralParams.push(CollateralParams(address(lock), LLTV, 0.3e18, address(oracle)));
        market.maturity = block.timestamp + 30 days;
        loan.mint(LENDER, 1000e18);
        lock.mint(BORROWER, 2000e18);
        vm.prank(LENDER);
        loan.approve(address(midnight), type(uint256).max);
        vm.startPrank(BORROWER);
        lock.approve(address(midnight), type(uint256).max);
        loan.approve(address(midnight), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev An order with a fixed rate of about 12% a year. The maker accepts it on the chain.
    function _order(address maker, bool lend) private returns (Offer memory o, bytes memory proof) {
        o.market = market;
        o.buy = lend;
        o.maker = maker;
        o.expiry = market.maturity;
        o.tick = TickLib.priceToTick(0.99e18, 4);
        o.group = keccak256("order");
        o.ratifier = address(ratifier);
        o.maxAssets = 1000e18;
        if (!lend) o.receiverIfMakerIsSeller = maker;
        bytes32 root = HashLib.hashOffer(o);
        vm.startPrank(maker);
        midnight.setIsAuthorized(address(ratifier), true, maker);
        ratifier.setIsRootRatified(maker, root, true);
        vm.stopPrank();
        proof = abi.encode(root, uint256(0), new bytes32[](0));
    }

    function _units(Offer memory o) private pure returns (uint256) {
        return uint256(o.maxAssets) * 1e18 / TickLib.tickToPrice(o.tick);
    }

    function _lock(uint256 amount) private {
        vm.prank(BORROWER);
        midnight.supplyCollateral(market, 0, amount, BORROWER);
    }

    function _borrowFromLendOrder() private returns (bytes32 id, uint256 units) {
        (Offer memory o, bytes memory proof) = _order(LENDER, true);
        units = _units(o);
        id = midnight.touchMarket(market);
        _lock(2000e18);
        vm.prank(BORROWER);
        midnight.take(o, proof, units, BORROWER, BORROWER, address(0), "");
    }

    function test_lendOrder_borrow_repay_and_collect() public {
        (bytes32 id, uint256 units) = _borrowFromLendOrder();
        assertApproxEqAbs(loan.balanceOf(BORROWER), 1000e18, 2);
        assertGt(units, 1008e18);
        assertEq(midnight.debt(id, BORROWER), units);
        assertEq(midnight.credit(id, LENDER), units);

        loan.mint(BORROWER, 20e18);
        vm.startPrank(BORROWER);
        midnight.repay(market, units, BORROWER, address(0), "");
        midnight.withdrawCollateral(market, 0, 2000e18, BORROWER, BORROWER);
        vm.stopPrank();
        vm.prank(LENDER);
        midnight.withdraw(market, units, LENDER, LENDER);
        assertApproxEqAbs(loan.balanceOf(LENDER), units, 2);
        assertEq(lock.balanceOf(BORROWER), 2000e18);
        assertEq(loan.balanceOf(address(midnight)), 0);
    }

    function test_borrowOrder_is_filled_by_a_lender() public {
        _lock(2000e18);
        (Offer memory o, bytes memory proof) = _order(BORROWER, false);
        uint256 units = _units(o);
        vm.prank(LENDER);
        midnight.take(o, proof, units, LENDER, address(0), address(0), "");
        assertApproxEqAbs(loan.balanceOf(BORROWER), 1000e18, 2);
        assertEq(midnight.credit(midnight.touchMarket(market), LENDER), units);
    }

    function test_a_cancelled_order_cannot_be_taken() public {
        (Offer memory o, bytes memory proof) = _order(LENDER, true);
        vm.prank(LENDER);
        ratifier.setIsRootRatified(LENDER, HashLib.hashOffer(o), false);
        _lock(2000e18);
        vm.expectRevert(ISetterRatifier.NotRatified.selector);
        vm.prank(BORROWER);
        midnight.take(o, proof, 1e18, BORROWER, BORROWER, address(0), "");
    }

    function test_a_loan_above_the_limit_is_refused() public {
        (Offer memory o, bytes memory proof) = _order(LENDER, true);
        _lock(1400e18);
        uint256 units = _units(o);
        vm.expectRevert(IMidnight.SellerIsLiquidatable.selector);
        vm.prank(BORROWER);
        midnight.take(o, proof, units, BORROWER, BORROWER, address(0), "");
    }

    function test_a_late_loan_can_be_liquidated() public {
        (bytes32 id,) = _borrowFromLendOrder();
        vm.warp(market.maturity + 1 hours);
        loan.mint(address(this), 500e18);
        loan.approve(address(midnight), type(uint256).max);
        midnight.liquidate(market, 0, 0, 500e18, BORROWER, true, address(this), address(0), "");
        assertGt(lock.balanceOf(address(this)), 500e18);
        assertLt(midnight.debt(id, BORROWER), 600e18);
    }

    /// @dev Why the P2P part must wait for the Osaka rules on a chain: without them even a health check stops.
    function test_midnight_does_not_work_without_osaka() public {
        (bytes32 id,) = _borrowFromLendOrder();
        assertTrue(midnight.isHealthy(market, id, BORROWER));
        vm.setEvmVersion("prague");
        (bool ok,) = address(midnight).call{gas: 1e6}(abi.encodeCall(IMidnight.isHealthy, (market, id, BORROWER)));
        assertFalse(ok);
    }
}
