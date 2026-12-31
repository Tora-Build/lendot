// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {IMorpho, MarketParams, Market, Id} from "morpho-blue/src/interfaces/IMorpho.sol";
import {IOracle} from "morpho-blue/src/interfaces/IOracle.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {FullMath} from "@uniswap/v3-core/contracts/libraries/FullMath.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";
import {IPositionManager} from "./lib/Interfaces.sol";

/// @notice Step 6 of docs/deploy.md, and at any time later. Reads the chain and prints the state. It sends nothing and needs no key.
/// @dev FAIL means that something is wrong. Then the script reverts, so a scheduled job sees it. WARN is a risk to
/// know about.
contract HealthCheck is LaunchScript {
    using MarketParamsLib for MarketParams;

    uint256 internal constant MAX_DEVIATION_BPS = 500;
    uint256 internal constant MAX_POSITIONS = 100;
    bytes32 internal constant IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    uint256 public fails;
    uint256 public warnings;

    error Unhealthy(uint256 fails);
    error BadIssuerCall(address token, bytes call);

    /// @dev Uses the deployer in the record file, or DEPLOYER when there is no file.
    function run() external {
        Config memory c = loadConfig();
        string memory path = _recordPath();
        bool recorded = vm.exists(path);
        string memory json = recorded ? vm.readFile(path) : "";
        address deployer = recorded ? vm.parseJsonAddress(json, ".deployer") : vm.envAddress("DEPLOYER");
        address owner = _envAddress("OWNER_MULTISIG", address(0));
        Deployment memory d = predict(c, deployer);
        if (recorded) {
            _check(vm.parseJsonAddress(json, ".morpho") == d.morpho, "record file has the right Morpho");
            _check(vm.parseJsonAddress(json, ".adaptiveCurveIrm") == d.irm, "record file has the right IRM");
            _check(vm.parseJsonAddress(json, ".uniswapV3Oracle") == d.source, "record file has the right source");
            _check(
                vm.parseJsonAddress(json, ".markets[0].oracle") == d.oracleBaseInQuote
                    && vm.parseJsonAddress(json, ".markets[1].oracle") == d.oracleQuoteInBase,
                "record file has the right price adapters"
            );
        }
        execute(c, d, owner, _envAddress("FEE_RECIPIENT", owner));
        if (fails > 0) revert Unhealthy(fails);
    }

    /// @param owner The expected owner. Zero means unknown: then the check only looks for a bad owner.
    function execute(Config memory c, Deployment memory d, address owner, address feeRecipient) public {
        _checkChain(c);
        _check(true, "chain, DEX and CreateX code");
        _tokenCode(c.baseSymbol, c.baseHash);
        _tokenCode(c.quoteSymbol, c.quoteHash);
        if (!_code(d)) return _summary();
        _owner(c, d, owner, feeRecipient);
        _markets(c, d);
        _pool(c);
        _issuer(c, d, c.base, c.baseSymbol, c.baseIssuer);
        _issuer(c, d, c.quote, c.quoteSymbol, c.quoteIssuer);
        _summary();
    }

    /// @dev The address proves the code, see `LaunchScript._predict`. The hash is printed for the records.
    function _code(Deployment memory d) private returns (bool all) {
        all = _codeAt("Morpho", d.morpho);
        all = _codeAt("AdaptiveCurveIrm", d.irm) && all;
        all = _codeAt("UniswapV3Oracle", d.source) && all;
        all = _codeAt("OracleBaseInQuote", d.oracleBaseInQuote) && all;
        all = _codeAt("OracleQuoteInBase", d.oracleQuoteInBase) && all;
        // Optional contracts.
        if (d.bundler3.code.length > 0) _codeAt("Bundler3", d.bundler3);
        if (d.generalAdapter1.code.length > 0) _codeAt("GeneralAdapter1", d.generalAdapter1);
    }

    function _codeAt(string memory name, address target) private returns (bool ok) {
        ok = target.code.length > 0;
        _check(ok, string.concat(name, " has the audited or reviewed code"));
        console.log("       address", target);
        if (ok) console.log("       code hash", vm.toString(target.codehash));
    }

    function _owner(Config memory c, Deployment memory d, address expected, address feeRecipient) private {
        IMorpho morpho = IMorpho(d.morpho);
        address owner = morpho.owner();
        console.log("       owner", owner);
        _check(owner != d.deployer, "the deployer does not own Morpho");
        if (owner == address(0)) {
            _warn(false, "Morpho has no owner any more");
        } else {
            if (expected != address(0)) _check(owner == expected, "Morpho has the expected owner");
            else _warn(false, "OWNER_MULTISIG is not set, so the owner is not compared");
            (uint256 threshold, address[] memory signers) = _multisigInfo(owner);
            _printMultisig(owner, threshold, signers);
            _warn(
                threshold >= 2 && signers.length >= threshold, "the owner is a multisig that needs 2 or more signatures"
            );
        }
        address recipient = morpho.feeRecipient();
        console.log("       fee recipient", recipient);
        _check(recipient != address(0), "a fee recipient is set");
        if (feeRecipient != address(0)) _check(recipient == feeRecipient, "the fee recipient is as expected");
        _check(morpho.isIrmEnabled(d.irm), "the interest model is enabled");
        _check(morpho.isLltvEnabled(c.lltv), "the LLTV is enabled");
    }

    function _markets(Config memory c, Deployment memory d) private {
        (uint160 sqrtPrice,,,,,,) = IUniswapV3Pool(c.pool).slot0();
        // The pool price is token1 per token0.
        uint256 token0Price = FullMath.mulDiv(FullMath.mulDiv(sqrtPrice, sqrtPrice, 1 << 96), 1e36, 1 << 96);
        bool baseIsToken0 = c.base < c.quote;
        MarketParams[2] memory m = markets(c, d);
        for (uint256 i; i < 2; ++i) {
            (string memory loan, string memory collateral, uint256 decimals) =
                i == 0 ? (c.quoteSymbol, c.baseSymbol, c.quoteDecimals) : (c.baseSymbol, c.quoteSymbol, c.baseDecimals);
            console.log(string.concat("Market: collateral ", collateral, ", loan ", loan));
            Id id = m[i].id();
            console.log("       id", vm.toString(Id.unwrap(id)));
            Market memory s = IMorpho(d.morpho).market(id);
            _check(s.lastUpdate != 0, "the market exists");
            _check(s.fee == c.fee, "the fee is as configured");
            _warn(
                _missingDeadSupply(c.deadSupply[i], IMorpho(d.morpho), id) == 0,
                "a dead supply protects the empty market"
            );
            _check(_sharesAreNormal(s), "the number of borrow shares is normal (if not: RepairMarket)");
            _warn(s.totalBorrowAssets >= MIN_BORROW, "the market has a loan, so nobody can inflate the borrow shares");
            console.log(
                "       supply and borrow, whole tokens",
                s.totalSupplyAssets / 10 ** decimals,
                s.totalBorrowAssets / 10 ** decimals
            );
            uint256 spot = (i == 0) == baseIsToken0 ? token0Price : FullMath.mulDiv(1e36, 1e36, token0Price);
            _price(m[i].oracle, spot);
        }
    }

    function _price(address oracle, uint256 spot) private {
        try IOracle(oracle).price() returns (uint256 twap) {
            _check(twap > 0, "the oracle gives a price");
            uint256 diff = twap > spot ? twap - spot : spot - twap;
            uint256 bps = spot == 0 ? type(uint256).max : FullMath.mulDiv(diff, 10_000, spot);
            console.log("       TWAP", vm.toString(twap));
            console.log("       spot", vm.toString(spot));
            console.log("       difference in basis points", bps);
            _warn(bps <= MAX_DEVIATION_BPS, "the TWAP is within 5% of the pool price");
        } catch {
            _check(false, "the oracle gives a price");
        }
    }

    function _pool(Config memory c) private {
        IUniswapV3Pool pool = IUniswapV3Pool(c.pool);
        (, int24 tick,, uint16 active, uint16 next,,) = pool.slot0();
        console.log("Pool: cardinality active, requested", active, next);
        _check(active >= c.cardinality, "the pool stores enough observations for the TWAP window");
        (uint128 lower,,,,,,,) = pool.ticks(-_maxTick(c));
        (uint128 upper,,,,,,,) = pool.ticks(_maxTick(c));
        _warn(lower > 0 && upper > 0, "the pool has liquidity over the full price range");

        uint256 total = pool.liquidity();
        _warn(total > 0, "the pool has active liquidity");
        if (c.mainLp == address(0)) return;
        uint256 share = total == 0 ? 0 : _mainLpLiquidity(c, tick) * 100 / total;
        console.log("       percent of the active liquidity that the main LP owns:", share);
        _warn(share <= 50, "the main LP owns half of the active liquidity or less");
    }

    /// @dev Counts positions that are in range now, in the position manager of the DEX.
    function _mainLpLiquidity(Config memory c, int24 tick) private view returns (uint256 sum) {
        IPositionManager nft = IPositionManager(c.positionManager);
        uint256 n = nft.balanceOf(c.mainLp);
        if (n > MAX_POSITIONS) {
            console.log("       only the first 100 positions of the main LP are counted, of", n);
            n = MAX_POSITIONS;
        }
        (address t0, address t1) = _sorted(c);
        for (uint256 i; i < n; ++i) {
            IPositionManager.Position memory p = nft.positions(nft.tokenOfOwnerByIndex(c.mainLp, i));
            if (p.token0 == t0 && p.token1 == t1 && p.fee == c.poolFee && p.tickLower <= tick && tick < p.tickUpper) {
                sum += p.liquidity;
            }
        }
    }

    /// @dev Only for a token with an `issuer` in the configuration.
    function _issuer(Config memory c, Deployment memory d, address token, string memory symbol, Issuer memory t)
        private
    {
        if (bytes(t.owner).length > 0) {
            console.log(string.concat(symbol, ": owner"), address(uint160(_read(token, t.owner))));
        }
        if (bytes(t.paused).length > 0) {
            _check(_read(token, t.paused) == 0, string.concat(symbol, " is not paused"));
        }
        if (bytes(t.blocked).length > 0) {
            _check(!_blocked(token, t.blocked, d.morpho), string.concat(symbol, " does not block Morpho"));
            _check(!_blocked(token, t.blocked, c.pool), string.concat(symbol, " does not block the pool"));
        }
        if (t.implementation != address(0)) {
            address implementation = address(uint160(uint256(vm.load(token, IMPLEMENTATION_SLOT))));
            console.log("       implementation", implementation);
            _warn(
                implementation == t.implementation, string.concat("the ", symbol, " code is the code that was reviewed")
            );
        }
    }

    function _blocked(address token, string memory signature, address account) private view returns (bool) {
        return _word(token, abi.encodeWithSignature(signature, account)) != 0;
    }

    function _read(address token, string memory signature) private view returns (uint256) {
        return _word(token, abi.encodeWithSignature(signature));
    }

    /// @dev A wrong signature in the configuration must not look like "not paused".
    function _word(address token, bytes memory call) private view returns (uint256) {
        (bool ok, bytes memory data) = token.staticcall(call);
        if (!ok || data.length != 32) revert BadIssuerCall(token, call);
        return abi.decode(data, (uint256));
    }

    function _tokenCode(string memory symbol, bytes32 expected) private {
        if (expected != 0) _check(true, string.concat(symbol, " code"));
        else console.log("[NOTE] the code of this token is not compared:", symbol);
    }

    function _check(bool ok, string memory text) private {
        if (!ok) ++fails;
        console.log(ok ? "[ OK ]" : "[FAIL] not true:", text);
    }

    function _warn(bool ok, string memory text) private {
        if (!ok) ++warnings;
        console.log(ok ? "[ OK ]" : "[WARN] not true:", text);
    }

    function _summary() private view {
        console.log("Result: FAIL, WARN", fails, warnings);
    }
}
