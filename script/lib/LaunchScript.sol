// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {console} from "forge-std/console.sol";
import {IMorpho, Market, MarketParams, Position, Id} from "morpho-blue/src/interfaces/IMorpho.sol";
import {IOracle} from "morpho-blue/src/interfaces/IOracle.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {SharesMathLib} from "morpho-blue/src/libraries/SharesMathLib.sol";
import {IUniswapV3Factory} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Factory.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {TickMath} from "@uniswap/v3-core/contracts/libraries/TickMath.sol";
import {MorphoTwapOracle} from "../../src/MorphoTwapOracle.sol";
import {AuditedCode} from "./AuditedCode.sol";
import {ICreateX, IMultisig, IWrappedNative} from "./Interfaces.sol";

/// @notice Shared parts of all scripts: configuration, chain checks, addresses and state checks.
/// @dev Each script has `run()`, which reads the environment, and `execute(...)`, which tests can call.
abstract contract LaunchScript is Script {
    using MarketParamsLib for MarketParams;
    using SharesMathLib for uint256;

    /// @dev Everything about one chain, from config/<chain id>.json.
    struct Config {
        uint256 chainId;
        string nativeSymbol;
        /// @dev The two tokens of the pool. The order in the pool does not matter.
        address base;
        address quote;
        string baseSymbol;
        string quoteSymbol;
        uint8 baseDecimals;
        uint8 quoteDecimals;
        /// @dev The one that wraps the native coin, or zero.
        address wrappedNative;
        address factory;
        address swapRouter;
        address positionManager;
        address pool;
        uint24 poolFee;
        /// @dev Optional. HealthCheck tells how much of the pool this account owns.
        address mainLp;
        address createX;
        /// @dev Optional. Without them no multisig is accepted, see `_checkOwner`.
        address safeL2;
        address safeSingleton;
        uint256 lltv;
        uint256 fee;
        /// @dev By market, in units of its loan token. See `markets` for the order.
        uint256[2] deadSupply;
        uint256[2] openingLoan;
        uint32 twapWindow;
        uint16 cardinality;
        uint16 cardinalityBatch;
        bytes32 factoryHash;
        bytes32 poolHash;
        /// @dev Optional. Zero means that the code of the token is not compared.
        bytes32 baseHash;
        bytes32 quoteHash;
        bytes32 createXHash;
        bytes32 safeL2Hash;
        bytes32 safeSingletonHash;
        Issuer baseIssuer;
        Issuer quoteIssuer;
    }

    /// @dev Optional, for a token whose issuer has power over it. Each function is a signature such as "paused()".
    /// Empty means that the token does not have it.
    struct Issuer {
        string owner;
        string paused;
        string blocked;
        address implementation;
    }

    struct Deployment {
        address deployer;
        address morpho;
        address irm;
        address source;
        address oracleBaseInQuote;
        address oracleQuoteInBase;
        address bundler3;
        address generalAdapter1;
    }

    /// @param signers The expected owners of the multisig, in any order.
    /// @param unsafeConfirm Repeats `multisig` to accept an owner that is not a multisig. Normally zero.
    struct NewOwner {
        address multisig;
        address[] signers;
        address feeRecipient;
        address unsafeConfirm;
    }

    /// @dev In the simulation no time passes after createMarket, so no interest is computed and the gas estimate is
    /// too low. On the chain time passes. Fixed limits solve this. The real use is below half of them.
    uint256 internal constant ACCRUE_GAS = 400_000;
    uint256 internal constant BORROW_GAS = 800_000;
    /// @dev Below this amount of loans anyone can push up the number of borrow shares. See IMorpho.sol.
    uint256 internal constant MIN_BORROW = 1e4;
    /// @dev Morpho starts with 1e6 shares per unit. Interest only lowers this number.
    uint256 internal constant MAX_SHARES_PER_UNIT = 1e9;

    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;
    string private constant SALT_PREFIX = "lending/v1/";

    error NoConfig(string path);
    error WrongChain(uint256 expected, uint256 actual);
    error UnexpectedCode(string name, address target, bytes32 actual);
    error WrongPool(address expected, address actual);
    error NotDeployed(string name, address expected);
    error OwnerIsZero();
    error OwnerIsDeployer();
    error OwnerIsProtocolContract(address owner);
    error OwnerHasNoCode(address owner);
    error OwnerIsNotSafe(address owner, address singleton);
    error OwnerIsNotMultisig(address owner, uint256 threshold);
    error OwnerSignersMissing(string needed);
    error OwnerSignersDiffer(address owner, address[] actual);
    error OwnerHasBadSigner(address owner, address signer);
    error OwnerNeverUsed(address owner);
    error NeedTokens(string token, uint256 balance, uint256 needed);
    error BorrowSharesInflated(Id market, uint256 borrowAssets, uint256 borrowShares);
    error NotConfigured(string reason);

    /* CONFIGURATION */

    /// @notice Reads the file of the chain that the RPC gives.
    function loadConfig() public view returns (Config memory) {
        return loadConfig(block.chainid);
    }

    function loadConfig(uint256 chainId) public view returns (Config memory c) {
        string memory path = string.concat("config/", vm.toString(chainId), ".json");
        if (!vm.exists(path)) revert NoConfig(path);
        string memory j = vm.readFile(path);
        c.chainId = vm.parseJsonUint(j, ".chain.id");
        if (c.chainId != chainId) revert WrongChain(chainId, c.chainId);
        c.nativeSymbol = vm.parseJsonString(j, ".chain.nativeCurrency.symbol");
        c.base = vm.parseJsonAddress(j, ".tokens.base.address");
        c.quote = vm.parseJsonAddress(j, ".tokens.quote.address");
        c.baseSymbol = vm.parseJsonString(j, ".tokens.base.symbol");
        c.quoteSymbol = vm.parseJsonString(j, ".tokens.quote.symbol");
        c.baseDecimals = uint8(vm.parseJsonUint(j, ".tokens.base.decimals"));
        c.quoteDecimals = uint8(vm.parseJsonUint(j, ".tokens.quote.decimals"));
        if (vm.parseJsonBool(j, ".tokens.base.wrapsNative")) c.wrappedNative = c.base;
        else if (vm.parseJsonBool(j, ".tokens.quote.wrapsNative")) c.wrappedNative = c.quote;
        c.baseIssuer = _loadIssuer(j, ".tokens.base.issuer");
        c.quoteIssuer = _loadIssuer(j, ".tokens.quote.issuer");
        c.createX = vm.parseJsonAddress(j, ".createX");
        _loadDex(c, j);
        _loadMarket(c, j);
        c.safeL2 = _optionalAddress(j, ".safe.singletonL2");
        c.safeSingleton = _optionalAddress(j, ".safe.singleton");
        c.createXHash = vm.parseJsonBytes32(j, ".codeHash.createX");
        c.baseHash = _optionalHash(j, ".codeHash.base");
        c.quoteHash = _optionalHash(j, ".codeHash.quote");
        c.safeL2Hash = _optionalHash(j, ".codeHash.safeSingletonL2");
        c.safeSingletonHash = _optionalHash(j, ".codeHash.safeSingleton");
    }

    function _loadDex(Config memory c, string memory j) private view {
        c.factory = vm.parseJsonAddress(j, ".dex.v3Factory");
        c.swapRouter = vm.parseJsonAddress(j, ".dex.swapRouter");
        c.positionManager = vm.parseJsonAddress(j, ".dex.positionManager");
        c.pool = vm.parseJsonAddress(j, ".dex.pool");
        c.poolFee = uint24(vm.parseJsonUint(j, ".dex.poolFee"));
        c.mainLp = _optionalAddress(j, ".dex.mainLp");
        c.factoryHash = vm.parseJsonBytes32(j, ".codeHash.v3Factory");
        c.poolHash = vm.parseJsonBytes32(j, ".codeHash.pool");
    }

    function _loadMarket(Config memory c, string memory j) private pure {
        c.lltv = vm.parseJsonUint(j, ".market.lltv");
        c.fee = vm.parseJsonUint(j, ".market.fee");
        c.deadSupply = [vm.parseJsonUint(j, ".market.deadSupply.quote"), vm.parseJsonUint(j, ".market.deadSupply.base")];
        c.openingLoan =
            [vm.parseJsonUint(j, ".market.openingLoan.quote"), vm.parseJsonUint(j, ".market.openingLoan.base")];
        c.twapWindow = uint32(vm.parseJsonUint(j, ".oracle.twapWindow"));
        c.cardinality = uint16(vm.parseJsonUint(j, ".oracle.cardinality"));
        c.cardinalityBatch = uint16(vm.parseJsonUint(j, ".oracle.cardinalityBatch"));
    }

    function _loadIssuer(string memory j, string memory key) private view returns (Issuer memory t) {
        t.owner = _optionalString(j, string.concat(key, ".owner"));
        t.paused = _optionalString(j, string.concat(key, ".paused"));
        t.blocked = _optionalString(j, string.concat(key, ".blocked"));
        t.implementation = _optionalAddress(j, string.concat(key, ".implementation"));
    }

    function _optionalAddress(string memory j, string memory key) private view returns (address) {
        return vm.keyExistsJson(j, key) ? vm.parseJsonAddress(j, key) : address(0);
    }

    function _optionalHash(string memory j, string memory key) private view returns (bytes32) {
        return vm.keyExistsJson(j, key) ? vm.parseJsonBytes32(j, key) : bytes32(0);
    }

    function _optionalString(string memory j, string memory key) private view returns (string memory) {
        return vm.keyExistsJson(j, key) ? vm.parseJsonString(j, key) : "";
    }

    /// @dev Unset and empty both mean the default. A copied .env.example has empty values.
    function _envAddress(string memory name, address fallback_) internal view returns (address) {
        string memory value = vm.envOr(name, string(""));
        return bytes(value).length == 0 ? fallback_ : vm.parseAddress(value);
    }

    /// @dev Reads a list with commas. Empty gives an empty list.
    function _envAddresses(string memory name) internal view returns (address[] memory list) {
        string memory value = vm.envOr(name, string(""));
        if (bytes(value).length == 0) return list;
        string[] memory parts = vm.split(value, ",");
        list = new address[](parts.length);
        for (uint256 i; i < parts.length; ++i) {
            list[i] = vm.parseAddress(vm.trim(parts[i]));
        }
    }

    function _envNewOwner() internal view returns (NewOwner memory o) {
        o.multisig = vm.envAddress("OWNER_MULTISIG");
        o.signers = _envAddresses("OWNER_SIGNERS");
        o.feeRecipient = _envAddress("FEE_RECIPIENT", o.multisig);
        o.unsafeConfirm = _envAddress("UNSAFE_OWNER_CONFIRM", address(0));
    }

    function _envBool(string memory name) internal view returns (bool) {
        string memory value = vm.envOr(name, string(""));
        return bytes(value).length != 0 && vm.parseBool(value);
    }

    /* CHAIN */

    /// @dev A chain id is easy to copy, so the code of the DEX, CreateX and the tokens must also be the known code.
    function _checkChain(Config memory c) internal view {
        if (block.chainid != c.chainId) revert WrongChain(c.chainId, block.chainid);
        _checkCode("DEX factory", c.factory, c.factoryHash);
        _checkCode("DEX pool", c.pool, c.poolHash);
        if (c.baseHash != 0) _checkCode(c.baseSymbol, c.base, c.baseHash);
        if (c.quoteHash != 0) _checkCode(c.quoteSymbol, c.quote, c.quoteHash);
        _checkCode("CreateX", c.createX, c.createXHash);
        address pool = IUniswapV3Factory(c.factory).getPool(c.base, c.quote, c.poolFee);
        if (pool != c.pool) revert WrongPool(c.pool, pool);
    }

    function _checkCode(string memory name, address target, bytes32 expected) private view {
        if (target.codehash != expected) revert UnexpectedCode(name, target, target.codehash);
    }

    /// @dev Says if the pool can answer for the full window, and why not.
    function _oracleReady(Config memory c) internal view returns (bool ready, string memory reason) {
        IUniswapV3Pool pool = IUniswapV3Pool(c.pool);
        (,,, uint16 active, uint16 next,,) = pool.slot0();
        if (next < c.cardinality) return (false, "raise the cardinality first (PreparePool)");
        if (active < c.cardinality) {
            return (
                false,
                string.concat(
                    "the pool must write ", vm.toString(_writesNeeded(c)), " more time(s): see docs/deploy.md step 2"
                )
            );
        }
        uint32[] memory ago = new uint32[](2);
        ago[0] = c.twapWindow;
        try pool.observe(ago) {
            return (true, "");
        } catch {
            return (false, "the history is too short: wait one TWAP window");
        }
    }

    /// @notice Observations that the pool must write before it uses the raised cardinality.
    /// @dev The pool uses new slots only when it is at the end of the old ones. With one old slot that is the next
    /// write. If the pool writes between two raises, it is at the start of a longer list and needs many more.
    /// It writes at most once for each block timestamp.
    function _writesNeeded(Config memory c) internal view returns (uint256) {
        (,, uint16 index, uint16 active,,,) = IUniswapV3Pool(c.pool).slot0();
        return active >= c.cardinality ? 0 : active - index;
    }

    /// @dev The two tokens in the order of the pool.
    function _sorted(Config memory c) internal pure returns (address token0, address token1) {
        return c.base < c.quote ? (c.base, c.quote) : (c.quote, c.base);
    }

    /// @dev The largest tick that a position in this pool can use.
    function _maxTick(Config memory c) internal view returns (int24) {
        int24 spacing = IUniswapV3Pool(c.pool).tickSpacing();
        // forge-lint: disable-next-line(divide-before-multiply)
        return TickMath.MAX_TICK / spacing * spacing;
    }

    /* ADDRESSES */

    /// @dev Bytes 1-20 are the deployer and byte 21 is 1. CreateX then mixes the caller and the chain id into the
    /// salt. Another account gets another address, so nobody can take ours.
    function _salt(address deployer, string memory name) internal pure returns (bytes32) {
        bytes11 id = bytes11(keccak256(bytes(string.concat(SALT_PREFIX, name))));
        return bytes32(abi.encodePacked(deployer, bytes1(0x01), id));
    }

    /// @dev The CREATE2 address depends on the creation code and the arguments. So code at this address is always
    /// the result of exactly this creation code.
    function _predict(Config memory c, address deployer, string memory name, bytes memory initCode)
        internal
        pure
        returns (address)
    {
        bytes32 salt = keccak256(abi.encode(deployer, c.chainId, _salt(deployer, name)));
        return vm.computeCreate2Address(salt, keccak256(initCode), c.createX);
    }

    function _morphoCode(address deployer) internal view returns (bytes memory) {
        return bytes.concat(AuditedCode.morpho(), abi.encode(deployer));
    }

    function _irmCode(address morpho) internal view returns (bytes memory) {
        return bytes.concat(AuditedCode.adaptiveCurveIrm(), abi.encode(morpho));
    }

    function _sourceCode(Config memory c) internal view returns (bytes memory) {
        return
            bytes.concat(AuditedCode.uniswapV3Oracle(), abi.encode(c.base, c.quote, c.poolFee, c.twapWindow, c.factory));
    }

    function _oracleCode(address source, address collateral, address loan) internal pure returns (bytes memory) {
        return bytes.concat(type(MorphoTwapOracle).creationCode, abi.encode(source, collateral, loan));
    }

    function _generalAdapterCode(Config memory c, address bundler, address morpho)
        internal
        view
        returns (bytes memory)
    {
        return bytes.concat(AuditedCode.generalAdapter1(), abi.encode(bundler, morpho, c.wrappedNative));
    }

    /// @notice All addresses for one deployer. They are known before the deployment.
    function predict(Config memory c, address deployer) public view returns (Deployment memory d) {
        d.deployer = deployer;
        d.morpho = _predict(c, deployer, "Morpho", _morphoCode(deployer));
        d.irm = _predict(c, deployer, "AdaptiveCurveIrm", _irmCode(d.morpho));
        d.source = _predict(c, deployer, "UniswapV3Oracle", _sourceCode(c));
        d.oracleBaseInQuote = _predict(c, deployer, "OracleBaseInQuote", _oracleCode(d.source, c.base, c.quote));
        d.oracleQuoteInBase = _predict(c, deployer, "OracleQuoteInBase", _oracleCode(d.source, c.quote, c.base));
        d.bundler3 = _predict(c, deployer, "Bundler3", AuditedCode.bundler3());
        d.generalAdapter1 = _predict(c, deployer, "GeneralAdapter1", _generalAdapterCode(c, d.bundler3, d.morpho));
    }

    function _requireDeployed(Deployment memory d) internal view {
        if (d.morpho.code.length == 0) revert NotDeployed("Morpho", d.morpho);
        if (d.irm.code.length == 0) revert NotDeployed("AdaptiveCurveIrm", d.irm);
        if (d.source.code.length == 0) revert NotDeployed("UniswapV3Oracle", d.source);
        if (d.oracleBaseInQuote.code.length == 0) revert NotDeployed("OracleBaseInQuote", d.oracleBaseInQuote);
        if (d.oracleQuoteInBase.code.length == 0) revert NotDeployed("OracleQuoteInBase", d.oracleQuoteInBase);
    }

    /// @notice Market 0: collateral base, loan quote. Market 1: collateral quote, loan base.
    function markets(Config memory c, Deployment memory d) public pure returns (MarketParams[2] memory m) {
        m[0] = MarketParams(c.quote, c.base, d.oracleBaseInQuote, d.irm, c.lltv);
        m[1] = MarketParams(c.base, c.quote, d.oracleQuoteInBase, d.irm, c.lltv);
    }

    /* STATE */

    /// @dev Reverts unless the chain has everything that Configure must do.
    function _requireConfigured(Config memory c, Deployment memory d, address feeRecipient) internal view {
        IMorpho morpho = IMorpho(d.morpho);
        if (!morpho.isIrmEnabled(d.irm)) revert NotConfigured("the interest model is not enabled");
        if (!morpho.isLltvEnabled(c.lltv)) revert NotConfigured("the LLTV is not enabled");
        if (morpho.feeRecipient() != feeRecipient) revert NotConfigured("the fee recipient is wrong");
        MarketParams[2] memory m = markets(c, d);
        for (uint256 i; i < 2; ++i) {
            Id id = m[i].id();
            if (morpho.market(id).lastUpdate == 0) revert NotConfigured("a market is missing");
            if (morpho.market(id).fee != c.fee) revert NotConfigured("a market fee is wrong");
        }
    }

    /// @dev The two small positions that protect an empty market. Needed only until real users arrive, so this is
    /// checked at the launch and not later: anyone can repay the opening loan, and bad debt can lower the supply.
    function _requireOpened(Config memory c, Deployment memory d) internal view {
        MarketParams[2] memory m = markets(c, d);
        for (uint256 i; i < 2; ++i) {
            if (_missingDeadSupply(c.deadSupply[i], IMorpho(d.morpho), m[i].id()) > 0) {
                revert NotConfigured("a dead supply is missing");
            }
            _requireNormalShares(IMorpho(d.morpho), m[i].id());
            if (c.openingLoan[i] > 0 && IMorpho(d.morpho).market(m[i].id()).totalBorrowAssets < MIN_BORROW) {
                revert NotConfigured("an opening loan is missing");
            }
        }
    }

    /// @dev Compares the amount. Anyone can supply 1 wei for the dead address, so "it has a position" proves nothing.
    /// 1% is left for rounding.
    function _missingDeadSupply(uint256 target, IMorpho morpho, Id id) internal view returns (uint256) {
        Market memory s = morpho.market(id);
        uint256 has = morpho.position(id, DEAD).supplyShares.toAssetsDown(s.totalSupplyAssets, s.totalSupplyShares);
        return has >= target - target / 100 ? 0 : target - has;
    }

    function _sharesAreNormal(Market memory s) internal pure returns (bool) {
        return s.totalBorrowShares <= (uint256(s.totalBorrowAssets) + 1) * MAX_SHARES_PER_UNIT;
    }

    function _requireNormalShares(IMorpho morpho, Id id) internal view {
        Market memory s = morpho.market(id);
        if (!_sharesAreNormal(s)) revert BorrowSharesInflated(id, s.totalBorrowAssets, s.totalBorrowShares);
    }

    /* OPENING POSITIONS */

    /// @dev Call this inside a broadcast of `sender`. Opens a very small loan that `sender` never repays.
    /// With less than 1e4 units of loans, anyone can add borrow shares for nothing until each new loan overflows.
    /// Anyone can repay this loan too, so it is not a full protection. See docs/risks.md.
    /// The collateral is 100 times the loan, so interest does not make it unsafe.
    function _openingLoan(Config memory c, IMorpho morpho, MarketParams memory m, uint256 loan, address sender)
        internal
    {
        Id id = m.id();
        _requireNormalShares(morpho, id);
        Position memory p = morpho.position(id, sender);
        Market memory s = morpho.market(id);
        if (uint256(p.borrowShares).toAssetsUp(s.totalBorrowAssets, s.totalBorrowShares) >= loan) return;

        uint256 collateral = loan * 100 * 1e36 / IOracle(m.oracle).price();
        // The price can move between two runs. Half of the target is enough to continue.
        if (p.collateral < collateral / 2) {
            collateral -= p.collateral;
            _getTokens(c, m.collateralToken, sender, collateral);
            _allow(m.collateralToken, sender, address(morpho), collateral);
            morpho.supplyCollateral{gas: ACCRUE_GAS}(m, collateral, sender, "");
        }
        morpho.borrow{gas: BORROW_GAS}(m, loan, 0, sender, sender);
    }

    /// @dev Wraps the native coin when `sender` has too little of the wrapped one.
    function _getTokens(Config memory c, address token, address sender, uint256 amount) internal {
        uint256 balance = IERC20(token).balanceOf(sender);
        if (balance >= amount) return;
        if (token != c.wrappedNative) {
            revert NeedTokens(token == c.base ? c.baseSymbol : c.quoteSymbol, balance, amount);
        }
        if (sender.balance < amount - balance) {
            revert NeedTokens(c.nativeSymbol, sender.balance, amount - balance);
        }
        IWrappedNative(token).deposit{value: amount - balance}();
    }

    function _allow(address token, address sender, address spender, uint256 amount) internal {
        if (IERC20(token).allowance(sender, spender) < amount) IERC20(token).approve(spender, amount);
    }

    /// @dev `Morpho.setOwner` is one step and cannot be undone, so a wrong owner must fail here.
    /// `unsafeConfirm` accepts an owner that is not a multisig. The deployer, the zero address and the contracts of
    /// the system are never accepted.
    function _checkOwner(Config memory c, Deployment memory d, NewOwner memory o) internal view {
        address owner = o.multisig;
        if (owner == address(0)) revert OwnerIsZero();
        if (owner == d.deployer) revert OwnerIsDeployer();
        if (
            owner == d.morpho || owner == d.irm || owner == d.source || owner == d.oracleBaseInQuote
                || owner == d.oracleQuoteInBase || owner == d.bundler3 || owner == d.generalAdapter1 || owner == c.base
                || owner == c.quote || owner == c.pool || owner == c.factory || owner == c.positionManager
                || owner == c.swapRouter || owner == c.createX || owner == DEAD
        ) revert OwnerIsProtocolContract(owner);
        if (owner == o.unsafeConfirm) {
            console.log("WARNING: the multisig check is off for", owner);
            return;
        }
        if (owner.code.length == 0) revert OwnerHasNoCode(owner);
        // A Safe proxy keeps the address of its code in slot 0. Only the genuine Safe of this chain is accepted.
        address singleton = address(uint160(uint256(vm.load(owner, 0))));
        if (singleton == address(0) || (singleton != c.safeL2 && singleton != c.safeSingleton)) {
            revert OwnerIsNotSafe(owner, singleton);
        }
        _checkCode("Safe", singleton, singleton == c.safeL2 ? c.safeL2Hash : c.safeSingletonHash);
        (uint256 threshold, address[] memory signers) = _multisigInfo(owner);
        if (threshold < 2 || signers.length < threshold) revert OwnerIsNotMultisig(owner, threshold);
        _printMultisig(owner, threshold, signers);
        _checkSigners(d, o, signers);
        // A nonce above zero proves that the signers can send a transaction from it, on this chain.
        if (_readUint(owner, abi.encodeCall(IMultisig.nonce, ())) == 0) revert OwnerNeverUsed(owner);
    }

    /// @dev The same address can have other signers on another chain, so the list must be equal to the expected one.
    function _checkSigners(Deployment memory d, NewOwner memory o, address[] memory signers) private pure {
        if (o.signers.length == 0) revert OwnerSignersMissing("OWNER_SIGNERS=0x...,0x...");
        if (o.signers.length != signers.length) revert OwnerSignersDiffer(o.multisig, signers);
        for (uint256 i; i < signers.length; ++i) {
            address signer = signers[i];
            if (signer == address(0) || signer == d.deployer) revert OwnerHasBadSigner(o.multisig, signer);
            bool expected;
            for (uint256 j; j < signers.length; ++j) {
                if (j < i && signers[j] == signer) revert OwnerHasBadSigner(o.multisig, signer);
                if (o.signers[j] == signer) expected = true;
            }
            if (!expected) revert OwnerSignersDiffer(o.multisig, signers);
        }
    }

    function _printMultisig(address owner, uint256 threshold, address[] memory signers) internal pure {
        console.log("       multisig", owner);
        console.log("       signatures needed, number of signers:", threshold, signers.length);
        for (uint256 i; i < signers.length; ++i) {
            console.log("       signer", signers[i]);
        }
    }

    /// @dev Returns zero and an empty list when `target` does not answer like a Safe.
    function _multisigInfo(address target) internal view returns (uint256 threshold, address[] memory signers) {
        threshold = _readUint(target, abi.encodeCall(IMultisig.getThreshold, ()));
        (bool ok, bytes memory data) = target.staticcall(abi.encodeCall(IMultisig.getOwners, ()));
        // An address[] is an offset, a length and the items.
        if (!ok || data.length < 64 || data.length % 32 != 0) return (threshold, signers);
        (uint256 offset, uint256 length) = abi.decode(data, (uint256, uint256));
        if (offset == 32 && length == data.length / 32 - 2) signers = abi.decode(data, (address[]));
    }

    function _readUint(address target, bytes memory call) private view returns (uint256) {
        (bool ok, bytes memory data) = target.staticcall(call);
        return ok && data.length == 32 ? abi.decode(data, (uint256)) : 0;
    }

    /* RECORD */

    /// @dev A local anvil fork has the same chain id. It gets its own file. LOCAL_RECORD can name another one.
    function _recordPath() internal returns (string memory) {
        try vm.rpc("web3_clientVersion", "[]") returns (bytes memory version) {
            if (vm.contains(vm.toLowercase(string(version)), "anvil")) {
                return vm.envOr("LOCAL_RECORD", string("deployments/local.json"));
            }
        } catch {}
        return string.concat("deployments/", vm.toString(block.chainid), ".json");
    }

    function _isBroadcast() internal view returns (bool) {
        return vm.isContext(VmSafe.ForgeContext.ScriptBroadcast);
    }
}
