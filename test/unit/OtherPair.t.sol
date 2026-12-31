// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {LocalDex} from "../base/LocalDex.sol";
import {MockERC20} from "../base/MockERC20.sol";
import {MultisigMock} from "../fork/ForkBase.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {IMorpho, MarketParams, Market} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {IOracle} from "morpho-blue/src/interfaces/IOracle.sol";
import {LaunchScript} from "../../script/lib/LaunchScript.sol";
import {Deploy} from "../../script/Deploy.s.sol";
import {Configure, Handover} from "../../script/Configure.s.sol";
import {HealthCheck} from "../../script/HealthCheck.s.sol";

contract PausableMock is MockERC20 {
    bool public paused;

    constructor() MockERC20("USD", 6) {}

    function setPaused(bool on) external {
        paused = on;
    }
}

/// @notice The scripts with a pair that is different from chain 505 in each way that matters: the quote token is token0,
/// it has 6 decimals, no token wraps the native coin, and one token has an issuer that can only pause.
contract OtherPairTest is LocalDex {
    using MarketParamsLib for MarketParams;

    Deploy internal deploy;
    LaunchScript.Config internal c;
    address internal deployer = makeAddr("deployer");
    address internal multisig;
    address[] internal signers = [makeAddr("signer 1"), makeAddr("signer 2")];

    function setUp() public {
        vm.chainId(505);
        _deployDex();
        address usd = address(uint160(0x1000));
        address coin = address(uint160(0x2000));
        vm.etch(usd, address(new PausableMock()).code);
        vm.etch(coin, address(new MockERC20("COIN", 18)).code);
        // 1 COIN = 2,000 USD. token1 / token0 in base units is 1e18 / 2000e6 = 5e8, and its root is 22,360.
        IUniswapV3Pool p = _createPool(usd, coin, uint160(uint256(22_360) << 96));
        actor.mint(p, MIN_USABLE_TICK, MAX_USABLE_TICK, 1e18);
        _makeHistory(p, 3601, 3600);

        deploy = new Deploy();
        c = deploy.loadConfig();
        vm.etch(c.createX, _fixture("createx.runtime.hex"));
        vm.etch(c.safeL2, _fixture("safe-1.5.0-SafeL2.runtime.hex"));
        (c.base, c.quote, c.pool) = (coin, usd, address(p));
        (c.baseSymbol, c.quoteSymbol, c.baseDecimals, c.quoteDecimals) = ("COIN", "USD", 18, 6);
        c.wrappedNative = address(0);
        c.mainLp = address(0);
        (c.baseHash, c.poolHash) = (0, address(p).codehash);
        c.deadSupply = [uint256(1e6), 1e15];
        c.openingLoan = [uint256(1e5), 1e14];
        c.quoteIssuer = LaunchScript.Issuer("", "paused()", "", address(0));
        multisig = address(new MultisigMock(2, signers, 1));
    }

    function test_launch() public {
        LaunchScript.NewOwner memory o = LaunchScript.NewOwner(multisig, signers, multisig, address(0));
        LaunchScript.Deployment memory d = deploy.execute(c, deployer, false);
        MarketParams[2] memory m = deploy.markets(c, d);
        // Loan units for one collateral unit, times 1e36: 2000e6 / 1e18 and the inverse.
        assertApproxEqRel(IOracle(m[0].oracle).price(), 2000e24, 0.001e18, "USD for COIN");
        assertApproxEqRel(IOracle(m[1].oracle).price(), 5e44, 0.001e18, "COIN for USD");

        Configure configure = new Configure();
        // No token wraps the native coin, so the deployer must have both.
        MockERC20(c.quote).mint(deployer, 100e6);
        vm.expectRevert(abi.encodeWithSelector(LaunchScript.NeedTokens.selector, "COIN", 0, _baseNeeded(m[0])));
        configure.execute(c, deployer, o);
        // A revert leaves the broadcast of the script open.
        vm.stopBroadcast();
        MockERC20(c.base).mint(deployer, 1e18);
        configure.execute(c, deployer, o);
        new Handover().execute(c, deployer, o);
        for (uint256 i; i < 2; ++i) {
            Market memory s = IMorpho(d.morpho).market(m[i].id());
            assertEq(s.totalSupplyAssets, c.deadSupply[i], "dead supply");
            assertEq(s.totalBorrowAssets, c.openingLoan[i], "opening loan");
        }

        assertEq(_fails(d), 0, "healthy");
        PausableMock(c.quote).setPaused(true);
        assertEq(_fails(d), 1, "paused");
    }

    /// A wrong signature in the configuration must not look like "not paused".
    function test_wrongIssuerSignature() public {
        LaunchScript.Deployment memory d = deploy.execute(c, deployer, false);
        c.quoteIssuer.paused = "isPaused()";
        HealthCheck h = new HealthCheck();
        vm.expectRevert(
            abi.encodeWithSelector(HealthCheck.BadIssuerCall.selector, c.quote, abi.encodeWithSignature("isPaused()"))
        );
        h.execute(c, d, multisig, multisig);
    }

    function test_bundlerNeedsAWrappedCoin() public {
        vm.expectRevert(Deploy.NoWrappedNative.selector);
        deploy.execute(c, deployer, true);
    }

    function test_unknownChain() public {
        vm.expectRevert(abi.encodeWithSelector(LaunchScript.NoConfig.selector, "config/1.json"));
        deploy.loadConfig(1);
    }

    /// Without Safe addresses in the configuration, a contract with an empty slot 0 is not a Safe.
    function test_noSafeInTheConfiguration() public {
        deploy.execute(c, deployer, false);
        (c.safeL2, c.safeSingleton) = (address(0), address(0));
        address other = address(new MockERC20("X", 18));
        vm.store(other, 0, 0);
        Configure configure = new Configure();
        vm.expectRevert(abi.encodeWithSelector(LaunchScript.OwnerIsNotSafe.selector, other, address(0)));
        configure.execute(c, deployer, LaunchScript.NewOwner(other, signers, other, address(0)));
    }

    /// The collateral of the opening loan of market 0 is 100 times the loan.
    function _baseNeeded(MarketParams memory m) private view returns (uint256) {
        return c.openingLoan[0] * 100 * 1e36 / IOracle(m.oracle).price();
    }

    function _fails(LaunchScript.Deployment memory d) private returns (uint256) {
        HealthCheck h = new HealthCheck();
        h.execute(c, d, multisig, multisig);
        return h.fails();
    }
}
