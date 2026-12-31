// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {LendingBase} from "../base/LendingBase.sol";
import {MarketParams, Market, IMorpho, IMorphoBase} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {IOracle} from "morpho-blue/src/interfaces/IOracle.sol";
import {MockERC20} from "../base/MockERC20.sol";

interface ISolvency {
    function movePrice(int24 tick) external;
    function advance(uint256 secs) external;
}

/// @notice Does random actions of four users on both markets.
contract Handler {
    using MarketParamsLib for MarketParams;

    IMorpho immutable morpho;
    ISolvency immutable suite;
    MarketParams[2] markets;
    mapping(bytes32 => uint256) public done;

    constructor(IMorpho _morpho, MarketParams memory a, MarketParams memory b) {
        morpho = _morpho;
        suite = ISolvency(msg.sender);
        markets[0] = a;
        markets[1] = b;
        for (uint256 i; i < 4; ++i) {
            userList.push(new User(_morpho, a.loanToken, b.loanToken));
        }
    }

    User[] userList;

    function user(uint256 i) external view returns (address) {
        return address(userList[i]);
    }

    function supply(uint256 u, uint256 k, uint256 assets) external {
        (User w, MarketParams memory m) = _pick(u, k);
        assets = _cap(assets, k);
        MockERC20(m.loanToken).mint(address(w), assets);
        _try("supply", w, abi.encodeCall(IMorphoBase.supply, (m, assets, 0, address(w), "")));
    }

    function withdraw(uint256 u, uint256 k, uint256 shares) external {
        (User w, MarketParams memory m) = _pick(u, k);
        shares = 1 + shares % (morpho.position(m.id(), address(w)).supplyShares + 1);
        _try("withdraw", w, abi.encodeCall(IMorphoBase.withdraw, (m, 0, shares, address(w), address(w))));
    }

    function supplyCollateral(uint256 u, uint256 k, uint256 assets) external {
        (User w, MarketParams memory m) = _pick(u, k);
        assets = _cap(assets, k % 2 + 1);
        MockERC20(m.collateralToken).mint(address(w), assets);
        _try("supplyCollateral", w, abi.encodeCall(IMorphoBase.supplyCollateral, (m, assets, address(w), "")));
    }

    function withdrawCollateral(uint256 u, uint256 k, uint256 assets) external {
        (User w, MarketParams memory m) = _pick(u, k);
        assets = 1 + assets % (uint256(morpho.position(m.id(), address(w)).collateral) + 1);
        _try(
            "withdrawCollateral", w, abi.encodeCall(IMorphoBase.withdrawCollateral, (m, assets, address(w), address(w)))
        );
    }

    function borrow(uint256 u, uint256 k, uint256 part) external {
        (User w, MarketParams memory m) = _pick(u, k);
        Market memory s = morpho.market(m.id());
        uint256 free = s.totalSupplyAssets - s.totalBorrowAssets;
        // Near the limit of the user, so that price moves lead to liquidations.
        uint256 limit =
            uint256(morpho.position(m.id(), address(w)).collateral) * IOracle(m.oracle).price() / 1e36 * m.lltv / 1e18;
        uint256 assets = 1 + (free < limit ? free : limit) * (part % 100) / 100;
        _try("borrow", w, abi.encodeCall(IMorphoBase.borrow, (m, assets, 0, address(w), address(w))));
    }

    function repay(uint256 u, uint256 k, uint256 shares) external {
        (User w, MarketParams memory m) = _pick(u, k);
        shares = 1 + shares % (uint256(morpho.position(m.id(), address(w)).borrowShares) + 1);
        MockERC20(m.loanToken).mint(address(w), 1e30);
        _try("repay", w, abi.encodeCall(IMorphoBase.repay, (m, 0, shares, address(w), "")));
    }

    function liquidate(uint256 u, uint256 k, uint256 v, uint256 seized) external {
        (User w, MarketParams memory m) = _pick(u, k);
        MockERC20(m.loanToken).mint(address(w), 1e30);
        // Starts at a random user and stops at the first loan that can be liquidated.
        for (uint256 i; i < 4; ++i) {
            address victim = address(userList[(v % 4 + i) % 4]);
            uint256 all = morpho.position(m.id(), victim).collateral;
            uint256 part = seized % 2 == 0 ? all : 1 + seized % (all + 1);
            if (_try("liquidate", w, abi.encodeCall(IMorphoBase.liquidate, (m, victim, part, 0, "")))) return;
            uint256 shares = morpho.position(m.id(), victim).borrowShares;
            if (_try("liquidate", w, abi.encodeCall(IMorphoBase.liquidate, (m, victim, 0, shares, "")))) return;
        }
    }

    function movePrice(int24 tick) external {
        suite.movePrice(tick);
        ++done["movePrice"];
    }

    function advance(uint256 secs) external {
        suite.advance(1 + secs % 3 days);
        ++done["advance"];
    }

    function _pick(uint256 u, uint256 k) private view returns (User, MarketParams memory) {
        return (userList[u % 4], markets[k % 2]);
    }

    /// @dev Up to 10 million of the first loan token (QUOTE) or 250 million of the second (BASE).
    function _cap(uint256 x, uint256 k) private pure returns (uint256) {
        return 1 + x % (k % 2 == 0 ? 10_000_000e18 : 250_000_000e18);
    }

    function _try(bytes32 name, User w, bytes memory data) private returns (bool ok) {
        ok = w.act(data);
        if (ok) ++done[name];
    }
}

contract User {
    address immutable morpho;

    constructor(IMorpho _morpho, address a, address b) {
        morpho = address(_morpho);
        MockERC20(a).approve(address(_morpho), type(uint256).max);
        MockERC20(b).approve(address(_morpho), type(uint256).max);
    }

    function act(bytes calldata data) external returns (bool ok) {
        (ok,) = morpho.call(data);
    }
}

contract SolvencyTest is LendingBase {
    using MarketParamsLib for MarketParams;

    Handler handler;

    function setUp() public {
        _deployLending();
        handler = new Handler(morpho, marketA, marketB);
        bytes4[] memory s = new bytes4[](9);
        s[0] = Handler.supply.selector;
        s[1] = Handler.withdraw.selector;
        s[2] = Handler.supplyCollateral.selector;
        s[3] = Handler.withdrawCollateral.selector;
        s[4] = Handler.borrow.selector;
        s[5] = Handler.repay.selector;
        s[6] = Handler.liquidate.selector;
        s[7] = Handler.movePrice.selector;
        s[8] = Handler.advance.selector;
        targetSelector(FuzzSelector(address(handler), s));
        targetContract(address(handler));
        // The run starts with liquidity and loans, so that each action can succeed.
        for (uint256 k; k < 2; ++k) {
            handler.supply(k, k, 5_000_000e18);
            handler.supplyCollateral(k + 2, k, 40_000_000e18 - k * 39_000_000e18);
            handler.borrow(k + 2, k, 60);
        }
    }

    function movePrice(int24 tick) external {
        require(msg.sender == address(handler));
        _moveTo(pool, int24(bound(tick, -45_000, -20_000)));
    }

    function advance(uint256 secs) external {
        require(msg.sender == address(handler));
        _advance(secs);
    }

    /// Morpho holds at least all collateral plus all supply that is not lent out.
    function invariant_tokensCoverClaims() public view {
        for (uint256 t; t < 2; ++t) {
            MarketParams memory loan = t == 0 ? marketA : marketB;
            MarketParams memory coll = t == 0 ? marketB : marketA;
            Market memory s = morpho.market(loan.id());
            uint256 collateral;
            for (uint256 i; i < 4; ++i) {
                collateral += morpho.position(coll.id(), handler.user(i)).collateral;
            }
            assertGe(s.totalSupplyAssets, s.totalBorrowAssets, "lent more than supplied");
            uint256 claims = s.totalSupplyAssets - s.totalBorrowAssets + collateral;
            uint256 held = _balanceOf(loan.loanToken, address(morpho));
            assertGe(held, claims, "insolvent");
            // Morpho rounds a full repayment up by at most 1 wei and keeps it.
            assertLe(held - claims, handler.done("repay") + handler.done("liquidate"), "dust");
        }
    }

    /// The shares of all users and of the fee recipient are all the shares, and their value is not above the total.
    function invariant_sharesAddUp() public view {
        for (uint256 k; k < 2; ++k) {
            MarketParams memory m = k == 0 ? marketA : marketB;
            Market memory s = morpho.market(m.id());
            uint256 supplyShares = morpho.position(m.id(), owner).supplyShares;
            uint256 value = _supplied(m, owner);
            uint256 borrowShares;
            for (uint256 i; i < 4; ++i) {
                supplyShares += morpho.position(m.id(), handler.user(i)).supplyShares;
                borrowShares += morpho.position(m.id(), handler.user(i)).borrowShares;
                value += _supplied(m, handler.user(i));
            }
            assertEq(supplyShares, s.totalSupplyShares, "supply shares");
            assertEq(borrowShares, s.totalBorrowShares, "borrow shares");
            assertLe(value, s.totalSupplyAssets, "claims");
        }
    }

    /// No debt without collateral: Morpho removes bad debt in the liquidation that creates it.
    function invariant_noHiddenBadDebt() public view {
        for (uint256 k; k < 2; ++k) {
            MarketParams memory m = k == 0 ? marketA : marketB;
            for (uint256 i; i < 4; ++i) {
                if (morpho.position(m.id(), handler.user(i)).borrowShares > 0) {
                    assertGt(morpho.position(m.id(), handler.user(i)).collateral, 0);
                }
            }
        }
    }

    /// Each kind of action can succeed, so the invariants above are not empty.
    function test_handlerActionsSucceed() public {
        handler.repay(2, 0, 1e20);
        handler.withdraw(0, 0, 1e20);
        handler.withdrawCollateral(2, 0, 1e18);
        handler.borrow(2, 0, 50);
        handler.movePrice(-45_000);
        handler.advance(1 days);
        handler.liquidate(1, 0, 2, 0);
        bytes32[9] memory names = [
            bytes32("supply"),
            "withdraw",
            "supplyCollateral",
            "withdrawCollateral",
            "borrow",
            "repay",
            "liquidate",
            "movePrice",
            "advance"
        ];
        for (uint256 i; i < 9; ++i) {
            assertGt(handler.done(names[i]), 0, string(abi.encodePacked(names[i])));
        }
    }

    function afterInvariant() public {
        emit log_named_uint("supply", handler.done("supply"));
        emit log_named_uint("borrow", handler.done("borrow"));
        emit log_named_uint("repay", handler.done("repay"));
        emit log_named_uint("withdraw", handler.done("withdraw"));
        emit log_named_uint("liquidate", handler.done("liquidate"));
    }
}
