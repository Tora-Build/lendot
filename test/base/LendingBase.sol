// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {IMorpho, MarketParams, Id, Position, Market} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {SharesMathLib} from "morpho-blue/src/libraries/SharesMathLib.sol";
import {LocalDex} from "./LocalDex.sol";
import {MockERC20} from "./MockERC20.sol";
import {AuditedCode} from "../../script/lib/AuditedCode.sol";
import {MorphoTwapOracle} from "../../src/MorphoTwapOracle.sol";

/// @notice The full system on the local DEX, with the recommended parameters of docs/parameters.md.
abstract contract LendingBase is LocalDex {
    using MarketParamsLib for MarketParams;
    using SharesMathLib for uint256;

    uint32 internal constant WINDOW = 3600;
    uint16 internal constant CARDINALITY = 3601;
    uint256 internal constant LLTV = 0.625e18;
    uint256 internal constant FEE = 0.1e18;
    uint256 internal constant WAD = 1e18;

    IMorpho internal morpho;
    address internal irm;
    address internal source;
    /// @dev Collateral BASE, loan QUOTE.
    MarketParams internal marketA;
    /// @dev Collateral QUOTE, loan BASE.
    MarketParams internal marketB;

    address internal owner = makeAddr("owner multisig");
    address internal lender = makeAddr("lender");
    address internal borrower = makeAddr("borrower");
    address internal liquidator = makeAddr("liquidator");

    function _deployLending() internal {
        _deployDex();
        _createLivePool(10_000);
        _makeHistory(pool, CARDINALITY, WINDOW);
        _deployMarkets(WINDOW, LLTV);
    }

    function _deployMarkets(uint32 window, uint256 lltv) internal {
        morpho = IMorpho(_create(AuditedCode.morpho(), abi.encode(owner)));
        irm = _create(AuditedCode.adaptiveCurveIrm(), abi.encode(morpho));
        source = _create(AuditedCode.uniswapV3Oracle(), abi.encode(BASE, QUOTE, POOL_FEE, window, FACTORY));
        marketA = MarketParams(QUOTE, BASE, address(new MorphoTwapOracle(source, BASE, QUOTE)), irm, lltv);
        marketB = MarketParams(BASE, QUOTE, address(new MorphoTwapOracle(source, QUOTE, BASE)), irm, lltv);
        vm.startPrank(owner);
        morpho.enableIrm(irm);
        morpho.enableLltv(lltv);
        morpho.setFeeRecipient(owner);
        morpho.createMarket(marketA);
        morpho.createMarket(marketB);
        morpho.setFee(marketA, FEE);
        morpho.setFee(marketB, FEE);
        vm.stopPrank();
    }

    function _supply(MarketParams memory m, address who, uint256 assets) internal {
        _fund(m.loanToken, who, assets);
        vm.prank(who);
        morpho.supply(m, assets, 0, who, "");
    }

    function _collateral(MarketParams memory m, address who, uint256 assets) internal {
        _fund(m.collateralToken, who, assets);
        vm.prank(who);
        morpho.supplyCollateral(m, assets, who, "");
    }

    function _borrow(MarketParams memory m, address who, uint256 assets) internal {
        vm.prank(who);
        morpho.borrow(m, assets, 0, who, who);
    }

    function _fund(address token, address who, uint256 amount) internal {
        MockERC20(token).mint(who, amount);
        vm.prank(who);
        MockERC20(token).approve(address(morpho), type(uint256).max);
    }

    function _price(MarketParams memory m) internal view returns (uint256) {
        return MorphoTwapOracle(m.oracle).price();
    }

    /// @dev The largest borrow for `collateral`, rounded as Morpho does.
    function _maxBorrow(MarketParams memory m, uint256 collateral) internal view returns (uint256) {
        return collateral * _price(m) / 1e36 * m.lltv / WAD;
    }

    /// @dev Debt of `who`, rounded up. Correct only after interest is accrued.
    function _debt(MarketParams memory m, address who) internal view returns (uint256) {
        Market memory s = morpho.market(m.id());
        return uint256(morpho.position(m.id(), who).borrowShares).toAssetsUp(s.totalBorrowAssets, s.totalBorrowShares);
    }

    /// @dev Supply of `who`, rounded down. Correct only after interest is accrued.
    function _supplied(MarketParams memory m, address who) internal view returns (uint256) {
        Market memory s = morpho.market(m.id());
        return morpho.position(m.id(), who).supplyShares.toAssetsDown(s.totalSupplyAssets, s.totalSupplyShares);
    }

    function _balanceOf(address token, address who) internal view returns (uint256) {
        return MockERC20(token).balanceOf(who);
    }
}
