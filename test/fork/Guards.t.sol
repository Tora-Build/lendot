// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {IMorphoBase} from "morpho-blue/src/interfaces/IMorpho.sol";
import {ForkBase, MultisigMock} from "./ForkBase.sol";
import {LaunchScript} from "../../script/lib/LaunchScript.sol";
import {ICreateX, IPositionManager} from "../../script/lib/Interfaces.sol";
import {WritePool} from "../../script/WritePool.s.sol";
import {Deploy} from "../../script/Deploy.s.sol";
import {Configure, Handover} from "../../script/Configure.s.sol";
import {RenounceOwnership} from "../../script/RenounceOwnership.s.sol";
import {AuditedCode} from "../../script/lib/AuditedCode.sol";

interface IOwned {
    function owner() external view returns (address);
}

/// @notice The scripts stop when something is wrong.
contract GuardsTest is ForkBase {
    function test_wrongChain() public {
        vm.chainId(1);
        bytes memory e = abi.encodeWithSelector(LaunchScript.WrongChain.selector, 505, 1);
        vm.expectRevert(e);
        prepare.execute(c, deployer);
        vm.expectRevert(e);
        deploy.execute(c, deployer, false);
        vm.expectRevert(e);
        configure.execute(c, deployer, _owner(multisig, address(0)));
        vm.expectRevert(e);
        handover.execute(c, deployer, _owner(multisig, address(0)));
    }

    function test_copiedChainIdIsNotEnough() public {
        vm.etch(c.createX, hex"00");
        vm.expectRevert(
            abi.encodeWithSelector(LaunchScript.UnexpectedCode.selector, "CreateX", c.createX, keccak256(hex"00"))
        );
        prepare.execute(c, deployer);
    }

    /// Deploy says what is missing at each stage of the pool.
    function test_deployNeedsAReadyPool() public {
        (,,, uint16 active, uint16 next,,) = pool.slot0();
        vm.skip(active != 1 || next != 1, "the pool of this block is already prepared");
        _notReady("raise the cardinality first (PreparePool)");
        prepare.execute(c, deployer);
        _notReady("the pool must write 1 more time(s): see docs/deploy.md step 2");
        _advance(2);
        _fullRangePosition(1000e18, 50e18);
        _advance(c.twapWindow);
        _deploy(false);
        assertGt(d.morpho.code.length, 0);
    }

    /// The pool writes between two raises, so it needs many more writes. WritePool makes them.
    function test_writePoolRepairsAnEarlyWrite() public {
        (,,, uint16 active,,,) = pool.slot0();
        vm.skip(active != 1, "the pool of this block is already prepared");
        pool.increaseObservationCardinalityNext(51);
        _advance(2);
        _fullRangePosition(1000e18, 50e18);
        prepare.execute(c, deployer);
        _notReady("the pool must write 50 more time(s): see docs/deploy.md step 2");

        WritePool write = new WritePool();
        // The first run makes the position, which is one write. The tests have one timestamp for each run.
        for (uint256 i; i < 50; ++i) {
            _advance(2);
            write.execute(c, deployer, i == 1 ? 3 : 1);
        }
        (,,, active,,,) = pool.slot0();
        assertEq(active, c.cardinality);
        assertEq(IPositionManager(c.positionManager).balanceOf(deployer), 1, "one position");
        uint64 nonce = vm.getNonce(deployer);
        write.execute(c, deployer, 500);
        assertEq(vm.getNonce(deployer), nonce, "nothing to do");
        _advance(c.twapWindow);
        _deploy(false);
    }

    function _notReady(string memory reason) private {
        vm.expectRevert(abi.encodeWithSelector(Deploy.PoolNotReady.selector, reason));
        deploy.execute(c, deployer, false);
    }

    /// Another account uses our salt and our code before us. It gets another address and we get ours.
    function test_saltIsOnlyForTheDeployer() public {
        _prepare();
        LaunchScript.Deployment memory p = deploy.predict(c, deployer);
        bytes32 salt = bytes32(abi.encodePacked(deployer, bytes1(0x01), bytes11(keccak256("lending/v1/Morpho"))));
        bytes memory code = bytes.concat(AuditedCode.morpho(), abi.encode(deployer));
        vm.prank(trader);
        address other = ICreateX(c.createX).deployCreate2(salt, code);
        assertTrue(other != p.morpho, "taken");
        assertEq(p.morpho.code.length, 0);
        _deploy(false);
        assertEq(d.morpho, p.morpho);
    }

    /// The deployment stops after two contracts. The next run adds the others.
    function test_deployContinuesAfterAFailure() public {
        _prepare();
        LaunchScript.Deployment memory p = deploy.predict(c, deployer);
        uint256 snapshot = vm.snapshotState();
        _deploy(false);
        bytes memory morphoCode = d.morpho.code;
        vm.revertToState(snapshot);

        bytes32 salt = bytes32(abi.encodePacked(deployer, bytes1(0x01), bytes11(keccak256("lending/v1/Morpho"))));
        vm.prank(deployer);
        ICreateX(c.createX).deployCreate2(salt, bytes.concat(AuditedCode.morpho(), abi.encode(deployer)));
        assertEq(p.morpho.code, morphoCode);
        _deploy(false);
        assertEq(d.morpho, p.morpho);
        assertGt(d.oracleQuoteInBase.code.length, 0);
    }

    /// Configure stops at any step. The deployer is still the owner, Handover refuses, and the next run completes it.
    function test_configureContinuesAfterAFailure() public {
        _prepare();
        _deploy(false);
        vm.startPrank(deployer);
        morpho.enableIrm(d.irm);
        _handoverRefused("the LLTV is not enabled");
        vm.startPrank(deployer);
        morpho.enableLltv(c.lltv);
        _handoverRefused("the fee recipient is wrong");
        vm.startPrank(deployer);
        morpho.setFeeRecipient(multisig);
        vm.stopPrank();
        _handoverRefused("a market is missing");
        // Anyone can create the market at this point.
        vm.prank(trader);
        morpho.createMarket(m[0]);
        _handoverRefused("a market fee is wrong");
        assertEq(morpho.owner(), deployer);

        _configure();
        assertEq(_market(1).fee, c.fee);
        assertEq(morpho.owner(), deployer, "Configure does not change the owner");
        (uint256 fails,) = _health(multisig);
        // The deployer owns it, and it is not the expected owner.
        assertEq(fails, 2, "HealthCheck fails until Handover");
        _handover();
        (fails,) = _health(multisig);
        assertEq(fails, 0);
    }

    function _handoverRefused(string memory reason) private {
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(LaunchScript.NotConfigured.selector, reason));
        handover.execute(c, deployer, _owner(multisig, address(0)));
    }

    function test_ownerMustBeAMultisig() public {
        _prepare();
        _deploy(false);
        _configure();
        address eoa = makeAddr("eoa");

        _ownerRefused(address(0), address(0), abi.encodeWithSelector(LaunchScript.OwnerIsZero.selector));
        _ownerRefused(eoa, address(0), abi.encodeWithSelector(LaunchScript.OwnerHasNoCode.selector, eoa));
        address single = address(new MultisigMock(1, signers, 1));
        _ownerRefused(single, address(0), abi.encodeWithSelector(LaunchScript.OwnerIsNotMultisig.selector, single, 1));
        address broken = address(new MultisigMock(4, signers, 1));
        _ownerRefused(broken, address(0), abi.encodeWithSelector(LaunchScript.OwnerIsNotMultisig.selector, broken, 4));
        // A contract that is not a Safe. Its slot 0 is empty.
        address other = 0xcA11bde05977b3631167028862bE2a173976CA11;
        _ownerRefused(
            other, address(0), abi.encodeWithSelector(LaunchScript.OwnerIsNotSafe.selector, other, address(0))
        );
        // The confirmation must be the same address.
        _ownerRefused(eoa, multisig, abi.encodeWithSelector(LaunchScript.OwnerHasNoCode.selector, eoa));
        // These are refused also with the confirmation.
        _ownerRefused(
            d.morpho, d.morpho, abi.encodeWithSelector(LaunchScript.OwnerIsProtocolContract.selector, d.morpho)
        );
        _ownerRefused(c.quote, c.quote, abi.encodeWithSelector(LaunchScript.OwnerIsProtocolContract.selector, c.quote));
        assertEq(morpho.owner(), deployer);

        handover.execute(c, deployer, _owner(eoa, eoa));
        assertEq(morpho.owner(), eoa, "explicit override");
    }

    function _ownerRefused(address owner, address confirm, bytes memory e) private {
        vm.expectRevert(e);
        handover.execute(c, deployer, _owner(owner, confirm));
        vm.expectRevert(e);
        configure.execute(c, deployer, _owner(owner, confirm));
    }

    /// The deployer as "new owner" must not pass as "nothing to do".
    function test_deployerCannotStayOwner() public {
        _prepare();
        _deploy(false);
        _configure();
        vm.expectRevert(LaunchScript.OwnerIsDeployer.selector);
        handover.execute(c, deployer, _owner(deployer, deployer));
        vm.expectRevert(LaunchScript.OwnerIsDeployer.selector);
        configure.execute(c, deployer, _owner(deployer, deployer));
    }

    function test_configureNeedsQuoteForTheDeadSupply() public {
        _prepare();
        _deploy(false);
        deal(c.quote, deployer, 0);
        vm.expectRevert(abi.encodeWithSelector(LaunchScript.NeedTokens.selector, c.quoteSymbol, 0, c.deadSupply[0]));
        this.configureExternal();
    }

    function configureExternal() external {
        _configure();
    }

    function test_healthCheckSeesProblems() public {
        _all();
        (uint256 fails, uint256 warnings) = _health(multisig);
        assertEq(fails, 0);
        uint256 snapshot = vm.snapshotState();

        // The owner of QUOTE pauses it, with the real function.
        address quoteOwner = IOwned(c.quote).owner();
        vm.prank(quoteOwner);
        (bool ok,) = c.quote.call(abi.encodeWithSignature("pause()"));
        assertTrue(ok, "pause");
        (fails,) = _health(multisig);
        assertEq(fails, 1, "paused");
        vm.revertToState(snapshot);

        vm.prank(quoteOwner);
        (ok,) = c.quote.call(abi.encodeWithSignature("blockAccount(address)", d.morpho));
        assertTrue(ok, "block");
        (fails,) = _health(multisig);
        assertEq(fails, 1, "blocked");
        vm.revertToState(snapshot);

        (fails,) = _health(makeAddr("someone else"));
        assertEq(fails, 2, "wrong owner and wrong fee recipient");

        uint256 more;
        _trade(c.base, 200_000_000e18);
        (fails, more) = _health(multisig);
        assertEq(fails, 0);
        assertEq(more, warnings + 2, "TWAP far from the pool price, in both markets");
        vm.revertToState(snapshot);

        vm.prank(multisig);
        morpho.setFee(m[0], 0);
        (fails,) = _health(multisig);
        assertEq(fails, 1, "fee changed");
    }

    function test_renounce() public {
        _all();
        RenounceOwnership r = new RenounceOwnership();
        vm.expectRevert(abi.encodeWithSelector(RenounceOwnership.ConfirmMissing.selector, "CONFIRM_RENOUNCE=RENOUNCE"));
        r.execute(c, d, multisig, "");

        // A multisig gets the call to send. The script itself changes nothing.
        bytes memory data = r.execute(c, d, multisig, "RENOUNCE");
        assertEq(morpho.owner(), multisig);
        assertEq(data, abi.encodeCall(IMorphoBase.setOwner, (address(0))));
        vm.prank(multisig);
        (bool ok,) = d.morpho.call(data);
        assertTrue(ok);
        assertEq(morpho.owner(), address(0));
        assertEq(r.execute(c, d, multisig, "RENOUNCE").length, 0, "nothing to do");
        (uint256 fails,) = _health(address(0));
        assertEq(fails, 0, "no owner is a valid state");
    }
}
