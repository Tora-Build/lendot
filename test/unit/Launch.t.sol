// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {LendingBase} from "../base/LendingBase.sol";
import {MultisigMock} from "../fork/ForkBase.sol";
import {IMorpho, IMorphoBase, Id, Market, MarketParams} from "morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "morpho-blue/src/libraries/MarketParamsLib.sol";
import {ErrorsLib} from "morpho-blue/src/libraries/ErrorsLib.sol";
import {LaunchScript} from "../../script/lib/LaunchScript.sol";
import {Deploy} from "../../script/Deploy.s.sol";
import {Configure, Handover} from "../../script/Configure.s.sol";
import {RepairMarket} from "../../script/RepairMarket.s.sol";

interface ISafeFactory {
    function createProxyWithNonce(address singleton, bytes memory setup, uint256 salt) external returns (address);
}

/// @dev The parts of Safe 1.5.0 that the test uses.
interface ISafe {
    function VERSION() external view returns (string memory);
    function nonce() external view returns (uint256);
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;
    function getTransactionHash(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address refundReceiver,
        uint256 nonce
    ) external view returns (bytes32);
    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool);
}

/// @notice The real scripts with the real CreateX, DEX and Safe code, with no RPC. Only the tokens are mocks.
contract LaunchTest is LendingBase {
    using MarketParamsLib for MarketParams;

    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    Deploy internal deploy;
    Configure internal configure;
    Handover internal handover;
    LaunchScript.Config internal c;
    LaunchScript.Deployment internal d;
    MarketParams[2] internal m;
    address internal deployer = makeAddr("deployer");
    address internal attacker = makeAddr("attacker");
    address internal multisig;
    address[] internal signers = [makeAddr("signer 1"), makeAddr("signer 2"), makeAddr("signer 3")];

    function setUp() public {
        vm.chainId(505);
        _deployDex();
        _createLivePool(10_000);
        _makeHistory(pool, CARDINALITY, WINDOW);
        deploy = new Deploy();
        configure = new Configure();
        handover = new Handover();
        c = deploy.loadConfig();
        vm.etch(c.createX, _fixture("createx.runtime.hex"));
        assertEq(c.createX.codehash, c.createXHash, "the real CreateX");
        vm.etch(c.safeL2, _fixture("safe-1.5.0-SafeL2.runtime.hex"));
        c.baseHash = BASE.codehash;
        d = deploy.execute(c, deployer, false);
        morpho = IMorpho(d.morpho);
        MarketParams[2] memory both = deploy.markets(c, d);
        (m[0], m[1]) = (both[0], both[1]);
        multisig = address(new MultisigMock(2, signers, 1));
        _fund(QUOTE, deployer, 0.01e18);
        _fund(BASE, deployer, 1e18);
    }

    function _owner(address owner) private view returns (LaunchScript.NewOwner memory) {
        return LaunchScript.NewOwner(owner, signers, multisig, address(0));
    }

    function configureExternal() public {
        configure.execute(c, deployer, _owner(multisig));
    }

    function handoverExternal() public {
        handover.execute(c, deployer, _owner(multisig));
    }

    /* DEAD SUPPLY */

    /// Anyone can supply 1 wei for the dead address. Configure must still supply the full amount.
    function test_deadSupplyOfOneWeiIsNotEnough() public {
        _enable();
        for (uint256 i; i < 2; ++i) {
            vm.prank(attacker);
            morpho.createMarket(m[i]);
            _fund(m[i].loanToken, attacker, 1);
            vm.prank(attacker);
            morpho.supply(m[i], 1, 0, DEAD, "");
        }
        uint256 id = vm.snapshotState();
        vm.prank(deployer);
        (bool ok,) = QUOTE.call(abi.encodeWithSignature("transfer(address,uint256)", attacker, 0.01e18));
        assertTrue(ok);
        vm.expectPartialRevert(LaunchScript.NeedTokens.selector);
        this.configureExternal();
        // A revert leaves the broadcast of the script open.
        vm.stopBroadcast();
        vm.revertToState(id);

        configureExternal();
        for (uint256 i; i < 2; ++i) {
            assertApproxEqAbs(_supplied(m[i], DEAD), c.deadSupply[i], 2, "full dead supply");
        }
        handoverExternal();
    }

    /* BORROW SHARES */

    /// The attack from the warning in IMorpho.sol works on a market with no loan, also with a dead supply.
    function test_inflation_worksWithoutALoan() public {
        c.openingLoan = [uint256(0), 0];
        configureExternal();
        for (uint256 i; i < 2; ++i) {
            uint256 calls = _inflate(m[i], type(uint128).max);
            assertEq(calls, 108, "calls");
            assertEq(morpho.market(m[i].id()).totalBorrowAssets, 0, "for nothing");
            _expectNoBorrow(m[i], 1000e18);
            _expectNoBorrow(m[i], 1e6);
        }
    }

    /// With the opening loan the same calls add almost nothing.
    function test_inflation_openingLoanStopsIt() public {
        configureExternal();
        for (uint256 i; i < 2; ++i) {
            Id id = m[i].id();
            uint256 before = morpho.market(id).totalBorrowShares;
            _collateral(m[i], attacker, 1e18);
            vm.startPrank(attacker);
            for (uint256 n; n < 100; ++n) {
                // The most shares that still round down to 0 units.
                Market memory s = morpho.market(id);
                uint256 shares = (uint256(s.totalBorrowShares) + 1e6 - 1) / (uint256(s.totalBorrowAssets) + 1);
                (uint256 assets,) = morpho.borrow(m[i], 0, shares, attacker, attacker);
                assertEq(assets, 0);
            }
            vm.stopPrank();
            assertLt(morpho.market(id).totalBorrowShares, before + before / 1e6, "no growth");
            _useMarket(m[i]);
        }
    }

    /// The limit of the opening loan: anyone can repay it and then attack. RepairMarket makes it good again.
    function test_inflation_repayTheOpeningLoanThenAttackThenRepair() public {
        configureExternal();
        handoverExternal();
        address[] memory borrowers = new address[](2);
        (borrowers[0], borrowers[1]) = (attacker, makeAddr("no loan"));
        RepairMarket repair = new RepairMarket();
        address helper = makeAddr("helper");
        _fund(QUOTE, helper, 0.01e18);
        _fund(BASE, helper, 1e18);
        for (uint256 i; i < 2; ++i) {
            uint256 shares = morpho.position(m[i].id(), deployer).borrowShares;
            _fund(m[i].loanToken, attacker, 1e18);
            vm.prank(attacker);
            morpho.repay(m[i], 0, shares, deployer, "");
            _inflate(m[i], type(uint128).max);
            _expectNoBorrow(m[i], 1000e18);
        }

        // The wrong list repairs nothing and changes nothing.
        vm.expectPartialRevert(LaunchScript.BorrowSharesInflated.selector);
        repair.execute(c, d, helper, new address[](0));
        // A revert leaves the broadcast of the script open.
        vm.stopBroadcast();

        repair.execute(c, d, helper, borrowers);
        for (uint256 i; i < 2; ++i) {
            assertEq(morpho.position(m[i].id(), attacker).borrowShares, 0, "repaid");
            assertGe(morpho.market(m[i].id()).totalBorrowAssets, c.openingLoan[i], "a new opening loan");
            _useMarket(m[i]);
        }
        vm.recordLogs();
        repair.execute(c, d, helper, borrowers);
        assertEq(vm.getRecordedLogs().length, 0, "a second run does nothing");
    }

    /// RepairMarket must not pay a real loan by mistake.
    function test_repairRefusesARealLoan() public {
        c.openingLoan = [uint256(0), 0];
        configureExternal();
        _supply(m[0], lender, 1000e18);
        _collateral(m[0], borrower, 1_000_000e18);
        _borrow(m[0], borrower, 5000);
        _borrow(m[0], borrower, 1);
        // Below 1e4 units of loans, so the market needs an opening loan. The debt here is small and is repaid.
        address[] memory list = new address[](1);
        list[0] = borrower;
        c.openingLoan = [uint256(1e14), 1e14];
        address helper = makeAddr("helper");
        _fund(QUOTE, helper, 0.01e18);
        _fund(BASE, helper, 1e18);
        RepairMarket repair = new RepairMarket();
        uint256 id = vm.snapshotState();
        repair.execute(c, d, helper, list);
        vm.revertToState(id);
        // A real loan with an extreme number of shares cannot be made by a user, so write it.
        _borrow(m[0], borrower, 100e18);
        bytes32 slot = bytes32(uint256(keccak256(abi.encode(m[0].id(), uint256(3)))) + 1);
        assertEq(uint128(uint256(vm.load(address(morpho), slot))), 100e18 + 5001, "borrow slot");
        vm.store(address(morpho), slot, bytes32(uint256(100e18 + 5001) | (uint256(1e36) << 128)));
        vm.store(
            address(morpho),
            bytes32(uint256(keccak256(abi.encode(borrower, keccak256(abi.encode(m[0].id(), uint256(2)))))) + 1),
            bytes32(uint256(1e36) | (uint256(1_000_000e18) << 128))
        );
        vm.expectPartialRevert(RepairMarket.RealLoan.selector);
        repair.execute(c, d, helper, list);
    }

    /// Someone attacks between two transactions of Configure. The script must not lock the bad share price in.
    function test_configureStopsOnInflatedShares() public {
        _enable();
        for (uint256 i; i < 2; ++i) {
            morpho.createMarket(m[i]);
        }
        _inflate(m[0], 1e18);
        vm.expectPartialRevert(LaunchScript.BorrowSharesInflated.selector);
        this.configureExternal();
        // A revert leaves the broadcast of the script open.
        vm.stopBroadcast();

        uint256 shares = morpho.position(m[0].id(), attacker).borrowShares;
        _fund(QUOTE, lender, 10);
        vm.prank(lender);
        morpho.repay(m[0], 0, shares, attacker, "");
        configureExternal();
        handoverExternal();
    }

    /// Someone repays the opening loan before Handover. Handover refuses, and Configure opens it again.
    function test_handoverNeedsTheOpeningLoan() public {
        configureExternal();
        uint256 shares = morpho.position(m[1].id(), deployer).borrowShares;
        _fund(m[1].loanToken, attacker, 1e18);
        vm.prank(attacker);
        morpho.repay(m[1], 0, shares, deployer, "");
        vm.expectRevert(abi.encodeWithSelector(LaunchScript.NotConfigured.selector, "an opening loan is missing"));
        this.handoverExternal();
        configureExternal();
        handoverExternal();
        assertEq(morpho.owner(), multisig);
    }

    /// The opening loan is at 1% of its collateral, so years of interest do not make it unsafe.
    function test_openingLoanStaysSafe() public {
        configureExternal();
        for (uint256 i; i < 2; ++i) {
            for (uint256 n; n < 10; ++n) {
                _advance(365 days);
                morpho.accrueInterest(m[i]);
            }
            uint256 collateral = morpho.position(m[i].id(), deployer).collateral;
            assertLt(_debt(m[i], deployer) * 20, _maxBorrow(m[i], collateral), "after 10 years");
        }
    }

    /* MULTISIG CHECK */

    function test_ownerSignersMustBeTheExpectedOnes() public {
        configureExternal();
        address stranger = makeAddr("stranger");
        address[] memory list = new address[](3);
        (list[0], list[1], list[2]) = (signers[2], signers[0], signers[1]);
        address ok = address(new MultisigMock(2, list, 1));

        list[2] = stranger;
        address other = address(new MultisigMock(2, list, 1));
        _refused(other, abi.encodeWithSelector(LaunchScript.OwnerSignersDiffer.selector, other, list));
        list[2] = signers[0];
        address twice = address(new MultisigMock(2, list, 1));
        _refused(twice, abi.encodeWithSelector(LaunchScript.OwnerHasBadSigner.selector, twice, signers[0]));
        list[2] = address(0);
        address zero = address(new MultisigMock(2, list, 1));
        _refused(zero, abi.encodeWithSelector(LaunchScript.OwnerHasBadSigner.selector, zero, address(0)));
        list[2] = deployer;
        address own = address(new MultisigMock(2, list, 1));
        _refused(own, abi.encodeWithSelector(LaunchScript.OwnerHasBadSigner.selector, own, deployer));
        address more = address(new MultisigMock(2, new address[](4), 1));
        _refused(more, abi.encodeWithSelector(LaunchScript.OwnerSignersDiffer.selector, more, new address[](4)));
        address unused = address(new MultisigMock(2, signers, 0));
        _refused(unused, abi.encodeWithSelector(LaunchScript.OwnerNeverUsed.selector, unused));

        LaunchScript.NewOwner memory o = _owner(ok);
        o.signers = new address[](0);
        vm.expectPartialRevert(LaunchScript.OwnerSignersMissing.selector);
        handover.execute(c, deployer, o);
        assertEq(morpho.owner(), deployer);

        // The order does not matter.
        handover.execute(c, deployer, _owner(ok));
        assertEq(morpho.owner(), ok);
    }

    function _refused(address owner, bytes memory e) private {
        vm.expectRevert(e);
        handover.execute(c, deployer, _owner(owner));
    }

    /* SAFE */

    /// The real Safe 1.5.0 code, with real signatures: create, first transaction, take Morpho, change the fee.
    function test_safe() public {
        (address one, uint256 keyOne) = makeAddrAndKey("safe signer 1");
        (address two, uint256 keyTwo) = makeAddrAndKey("safe signer 2");
        address[] memory list = new address[](2);
        (list[0], list[1]) = (one, two);
        ISafeFactory factory = ISafeFactory(makeAddr("safe factory"));
        vm.etch(address(factory), _fixture("safe-1.5.0-SafeProxyFactory.runtime.hex"));
        bytes memory setup =
            abi.encodeCall(ISafe.setup, (list, 2, address(0), "", address(0), address(0), 0, payable(address(0))));
        ISafe safe = ISafe(factory.createProxyWithNonce(c.safeL2, setup, 0));
        assertEq(safe.VERSION(), "1.5.0");

        LaunchScript.NewOwner memory o = LaunchScript.NewOwner(address(safe), list, address(safe), address(0));
        vm.expectRevert(abi.encodeWithSelector(LaunchScript.OwnerNeverUsed.selector, safe));
        configure.execute(c, deployer, o);
        _send(safe, one, keyOne, keyTwo, address(safe), "");
        configure.execute(c, deployer, o);
        handover.execute(c, deployer, o);
        assertEq(morpho.owner(), address(safe));

        _send(safe, one, keyOne, keyTwo, d.morpho, abi.encodeCall(IMorphoBase.setFee, (m[0], 0.05e18)));
        assertEq(morpho.market(m[0].id()).fee, 0.05e18);
    }

    function _send(ISafe safe, address one, uint256 keyOne, uint256 keyTwo, address to, bytes memory data) private {
        bytes32 h = _safeHash(safe, to, data);
        // Safe wants the signatures in the order of the signer addresses.
        (uint256 first, uint256 second) = one < vm.addr(keyTwo) ? (keyOne, keyTwo) : (keyTwo, keyOne);
        _execute(safe, to, data, bytes.concat(_sign(first, h), _sign(second, h)));
    }

    function _safeHash(ISafe safe, address to, bytes memory data) private view returns (bytes32) {
        uint256 nonce = safe.nonce();
        return safe.getTransactionHash(to, 0, data, 0, 0, 0, 0, address(0), address(0), nonce);
    }

    function _execute(ISafe safe, address to, bytes memory data, bytes memory signatures) private {
        safe.execTransaction(to, 0, data, 0, 0, 0, 0, address(0), payable(address(0)), signatures);
    }

    function _sign(uint256 key, bytes32 h) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, h);
        return abi.encodePacked(r, s, v);
    }

    /// A contract that only answers like a Safe, or a Safe with other code, is refused.
    function test_onlyTheGenuineSafeIsAccepted() public {
        configureExternal();
        address fake = makeAddr("fake singleton");
        address other = address(new MultisigMock(2, signers, 1));
        vm.store(other, 0, bytes32(uint256(uint160(fake))));
        _refused(other, abi.encodeWithSelector(LaunchScript.OwnerIsNotSafe.selector, other, fake));
        vm.etch(c.safeL2, hex"00");
        vm.expectPartialRevert(LaunchScript.UnexpectedCode.selector);
        handover.execute(c, deployer, _owner(multisig));
    }

    /* HELPERS */

    function _enable() private {
        vm.startPrank(deployer);
        morpho.enableIrm(d.irm);
        morpho.enableLltv(c.lltv);
        vm.stopPrank();
    }

    /// @dev Borrows shares that are worth 0 units, until the total is near `target`.
    function _inflate(MarketParams memory p, uint256 target) private returns (uint256 calls) {
        _collateral(p, attacker, 1000);
        vm.startPrank(attacker);
        while (true) {
            uint256 total = morpho.market(p.id()).totalBorrowShares;
            uint256 shares = total + 1e6 - 1;
            if (total + shares > target) break;
            (uint256 assets,) = morpho.borrow(p, 0, shares, attacker, attacker);
            assertEq(assets, 0);
            ++calls;
        }
        vm.stopPrank();
    }

    function _expectNoBorrow(MarketParams memory p, uint256 amount) private {
        _supply(p, lender, amount);
        _collateral(p, borrower, 100_000_000e18);
        vm.prank(borrower);
        vm.expectRevert(bytes(ErrorsLib.MAX_UINT128_EXCEEDED));
        morpho.borrow(p, amount, 0, borrower, borrower);
    }

    function _useMarket(MarketParams memory p) private {
        _supply(p, lender, 1_000_000e18);
        _collateral(p, borrower, 100_000_000e18);
        _borrow(p, borrower, 500_000e18);
        assertApproxEqAbs(_debt(p, borrower), 500_000e18, 1e6);
    }
}
