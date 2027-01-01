// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {ISwapRouter} from "@uniswap/v3-periphery/contracts/interfaces/ISwapRouter.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {IMorpho, MarketParams, Position, Market} from "morpho-blue/src/interfaces/IMorpho.sol";
import {IOracle} from "morpho-blue/src/interfaces/IOracle.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {LaunchScript} from "../../script/lib/LaunchScript.sol";
import {IPositionManager, IWrappedNative} from "../../script/lib/Interfaces.sol";
import {PreparePool} from "../../script/PreparePool.s.sol";
import {Deploy} from "../../script/Deploy.s.sol";
import {Configure, Handover} from "../../script/Configure.s.sol";
import {HealthCheck} from "../../script/HealthCheck.s.sol";

/// @notice Answers like a Safe 1.5.0 of chain 505 that has sent `nonce` transactions.
contract MultisigMock {
    /// @dev Slot 0, where a Safe proxy keeps the address of its code.
    address private singleton = 0xB7C7e1F13EeF2B1CF10A4d1Ded21C993AF92479b;
    uint256 public immutable getThreshold;
    uint256 public immutable nonce;
    address[] private owners;

    constructor(uint256 threshold, address[] memory _owners, uint256 _nonce) {
        getThreshold = threshold;
        owners = _owners;
        nonce = _nonce;
    }

    function getOwners() external view returns (address[] memory) {
        return owners;
    }
}

/// @notice A fork of a real chain, id 505. The scripts run as they are, with the real DEX, tokens and CreateX.
/// @dev Needs FORK_RPC_URL. Without it these tests are skipped. All tests use one fixed block, so they give the same
/// result each time. FORK_BLOCK replaces it, if the RPC does not have this block any more.
///
/// One value is not the real one: the cardinality is 121, not 3,601. Each new slot is one RPC read on a fork.
/// 121 is enough, because the tests write a few observations only. PreparePoolTest and script/rehearse.sh use 3,601.
abstract contract ForkBase is Test {
    using MarketParamsLib for MarketParams;

    LaunchScript.Config internal c;
    LaunchScript.Deployment internal d;
    MarketParams[2] internal m;
    IMorpho internal morpho;
    IUniswapV3Pool internal pool;

    PreparePool internal prepare;
    Deploy internal deploy;
    Configure internal configure;
    Handover internal handover;

    uint256 internal constant DEFAULT_FORK_BLOCK = 20_619_000;

    address internal deployer = makeAddr("deployer");
    address internal multisig;
    address[] internal signers = [makeAddr("signer 1"), makeAddr("signer 2"), makeAddr("signer 3")];
    address internal trader = makeAddr("trader");

    function setUp() public virtual {
        string memory url = vm.envOr("FORK_RPC_URL", string(""));
        vm.skip(bytes(url).length == 0, "FORK_RPC_URL is not set");
        string memory number = vm.envOr("FORK_BLOCK", string(""));
        vm.createSelectFork(url, bytes(number).length == 0 ? DEFAULT_FORK_BLOCK : vm.parseUint(number));
        vm.skip(block.chainid != 505, "FORK_RPC_URL is not chain 505");

        prepare = new PreparePool();
        deploy = new Deploy();
        configure = new Configure();
        handover = new Handover();
        c = deploy.loadConfig();
        c.cardinality = 121;
        c.cardinalityBatch = 50;
        pool = IUniswapV3Pool(c.pool);
        multisig = address(new MultisigMock(2, signers, 1));

        vm.deal(deployer, 10 ether);
        deal(c.quote, deployer, 1 ether);
        vm.startPrank(trader);
        IERC20(c.quote).approve(c.swapRouter, type(uint256).max);
        IERC20(c.base).approve(c.swapRouter, type(uint256).max);
        IERC20(c.quote).approve(c.positionManager, type(uint256).max);
        IERC20(c.base).approve(c.positionManager, type(uint256).max);
        vm.stopPrank();
    }

    /* STEPS */

    function _prepare() internal {
        prepare.execute(c, deployer);
        _advance(2);
        _fullRangePosition(1_000_000e18, 50_000e18);
        _advance(c.twapWindow);
    }

    function _deploy(bool bundler) internal {
        d = deploy.execute(c, deployer, bundler);
        MarketParams[2] memory both = deploy.markets(c, d);
        (m[0], m[1]) = (both[0], both[1]);
        morpho = IMorpho(d.morpho);
    }

    function _configure() internal {
        configure.execute(c, deployer, _owner(multisig, address(0)));
    }

    function _handover() internal {
        handover.execute(c, deployer, _owner(multisig, address(0)));
    }

    function _owner(address owner, address confirm) internal view returns (LaunchScript.NewOwner memory) {
        return LaunchScript.NewOwner(owner, signers, multisig, confirm);
    }

    function _all() internal {
        _prepare();
        _deploy(false);
        _configure();
        _handover();
    }

    function _health(address owner) internal returns (uint256 fails, uint256 warnings) {
        HealthCheck h = new HealthCheck();
        h.execute(c, d, owner, owner);
        return (h.fails(), h.warnings());
    }

    /* CHAIN */

    function _advance(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
        vm.roll(vm.getBlockNumber() + secs * 2 / 3 + 1);
    }

    /// @dev The base token comes from its real deposit function. The quote token is written into the real token's storage.
    function _give(address token, address who, uint256 amount) internal {
        if (token == c.base) {
            vm.deal(who, who.balance + amount);
            vm.prank(who);
            IWrappedNative(token).deposit{value: amount}();
        } else {
            deal(token, who, IERC20(token).balanceOf(who) + amount);
        }
    }

    function _fullRangePosition(uint256 base, uint256 quote) internal {
        _give(c.base, trader, base);
        _give(c.quote, trader, quote);
        bool first = c.base < c.quote;
        vm.prank(trader);
        IPositionManager(c.positionManager)
            .mint(
                IPositionManager.MintParams({
                    token0: first ? c.base : c.quote,
                    token1: first ? c.quote : c.base,
                    fee: c.poolFee,
                    tickLower: -887220,
                    tickUpper: 887220,
                    amount0Desired: first ? base : quote,
                    amount1Desired: first ? quote : base,
                    amount0Min: 0,
                    amount1Min: 0,
                    recipient: trader,
                    deadline: type(uint256).max
                })
            );
    }

    /// @dev A real trade through the router of the DEX.
    function _trade(address tokenIn, uint256 amount) internal returns (uint256) {
        _give(tokenIn, trader, amount);
        vm.prank(trader);
        return ISwapRouter(c.swapRouter)
            .exactInputSingle(
                ISwapRouter.ExactInputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: tokenIn == c.base ? c.quote : c.base,
                    fee: c.poolFee,
                    recipient: trader,
                    deadline: type(uint256).max,
                    amountIn: amount,
                    amountOutMinimum: 0,
                    sqrtPriceLimitX96: 0
                })
            );
    }

    /* LENDING */

    function _supply(uint256 i, address who, uint256 amount) internal {
        _give(m[i].loanToken, who, amount);
        vm.startPrank(who);
        IERC20(m[i].loanToken).approve(address(morpho), type(uint256).max);
        morpho.supply(m[i], amount, 0, who, "");
        vm.stopPrank();
    }

    /// @dev Deposits `collateral` and borrows `percent` of the most that the market allows.
    function _borrow(uint256 i, address who, uint256 collateral, uint256 percent) internal returns (uint256 amount) {
        _give(m[i].collateralToken, who, collateral);
        amount = collateral * IOracle(m[i].oracle).price() / 1e36 * m[i].lltv / 1e18 * percent / 100;
        vm.startPrank(who);
        IERC20(m[i].collateralToken).approve(address(morpho), type(uint256).max);
        morpho.supplyCollateral(m[i], collateral, who, "");
        morpho.borrow(m[i], amount, 0, who, who);
        vm.stopPrank();
    }

    function _position(uint256 i, address who) internal view returns (Position memory) {
        return morpho.position(m[i].id(), who);
    }

    function _market(uint256 i) internal view returns (Market memory) {
        return morpho.market(m[i].id());
    }
}
