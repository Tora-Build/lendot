// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.19;

import {Test} from "forge-std/Test.sol";
import {IUniswapV3Factory} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Factory.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {TickMath} from "@uniswap/v3-core/contracts/libraries/TickMath.sol";
import {MockERC20} from "./MockERC20.sol";

/// @notice Trades and adds liquidity on a V3 pool. It mints the tokens it must pay, so amounts are the cost.
contract DexActor {
    function mint(IUniswapV3Pool pool, int24 lower, int24 upper, uint128 liquidity)
        external
        returns (uint256 amount0, uint256 amount1)
    {
        return pool.mint(address(this), lower, upper, liquidity, "");
    }

    function burn(IUniswapV3Pool pool, int24 lower, int24 upper, uint128 liquidity)
        external
        returns (uint256 amount0, uint256 amount1)
    {
        (amount0, amount1) = pool.burn(lower, upper, liquidity);
        pool.collect(address(this), lower, upper, type(uint128).max, type(uint128).max);
    }

    function swap(IUniswapV3Pool pool, bool zeroForOne, int256 amount, uint160 limit)
        external
        returns (int256 amount0, int256 amount1)
    {
        return pool.swap(address(this), zeroForOne, amount, limit, "");
    }

    /// @dev Each fork of Uniswap V3 can have other names for the two callbacks. Both have the same first two arguments:
    /// the amounts to pay. A negative amount is received.
    fallback() external {
        (int256 amount0, int256 amount1) = abi.decode(msg.data[4:], (int256, int256));
        if (amount0 > 0) _pay(IUniswapV3Pool(msg.sender).token0(), uint256(amount0));
        if (amount1 > 0) _pay(IUniswapV3Pool(msg.sender).token1(), uint256(amount1));
    }

    function _pay(address token, uint256 amount) private {
        MockERC20(token).mint(msg.sender, amount);
    }
}

/// @notice A real V3 factory and pool: the code and the addresses of the deployment on chain 505, with no RPC.
/// BASE is token0 and QUOTE is token1. Both have 18 decimals.
/// @dev test/unit/LocalDex.t.sol proves that the factory and pool runtime are equal to the code on chain 505.
abstract contract LocalDex is Test {
    address internal constant BASE = 0x044b2ED77214aeA517e811f5c80980511F8ff326;
    address internal constant QUOTE = 0x218Ccd2ad2450bcA719235b8fED2dBA39540CB30;
    address internal constant FACTORY = 0x97Dbc1528EBa37d8c35ae54Bd21F2C9Fe08d6e5E;
    address internal constant POOL = 0xb33aB49a8C0B1B22a6ADc8DB50595de3221C2a5c;
    uint24 internal constant POOL_FEE = 3000;
    int24 internal constant MIN_USABLE_TICK = -887220;
    int24 internal constant MAX_USABLE_TICK = 887220;

    IUniswapV3Factory internal factory = IUniswapV3Factory(FACTORY);
    IUniswapV3Pool internal pool = IUniswapV3Pool(POOL);
    DexActor internal actor;

    /// @dev Runs the factory creation code at its real address and puts mock tokens at the real token addresses.
    function _deployDex() internal {
        vm.warp(1_798_669_499);
        vm.roll(20_616_484);
        vm.etch(FACTORY, _fixture("505/v3-factory.creation.hex"));
        (bool ok, bytes memory runtime) = FACTORY.call("");
        require(ok, "factory constructor failed");
        vm.etch(FACTORY, runtime);
        vm.etch(BASE, address(new MockERC20("BASE", 18)).code);
        vm.etch(QUOTE, address(new MockERC20("QUOTE", 18)).code);
        actor = new DexActor();
    }

    function _createPool(address a, address b, uint160 sqrtPriceX96) internal returns (IUniswapV3Pool p) {
        p = IUniswapV3Pool(factory.createPool(a, b, POOL_FEE));
        p.initialize(sqrtPriceX96);
    }

    /// @dev Creates the BASE/QUOTE pool with the liquidity of block 20,616,484, times `bps` / 10,000.
    function _createLivePool(uint256 bps) internal {
        string memory json = vm.readFile("test/fixtures/505/v3-pool.json");
        int256[] memory ticks = vm.parseJsonIntArray(json, ".ticks");
        uint256[] memory liquidity = vm.parseJsonUintArray(json, ".segmentLiquidity");
        _createPool(BASE, QUOTE, uint160(vm.parseJsonUint(json, ".sqrtPriceX96")));
        for (uint256 i; i < liquidity.length; ++i) {
            uint256 l = liquidity[i] * bps / 10_000;
            if (l > 0) actor.mint(pool, int24(ticks[i]), int24(ticks[i + 1]), uint128(l));
        }
    }

    /// @dev Raises the observation capacity, writes one observation and lets `history` seconds pass.
    /// The new capacity is used only after the next write. A write needs a mint or burn in range, or a swap that
    /// changes the tick. A small swap inside one tick writes nothing.
    function _makeHistory(IUniswapV3Pool p, uint16 cardinality, uint256 history) internal {
        p.increaseObservationCardinalityNext(cardinality);
        _advance(2);
        _writeObservation(p);
        _advance(history);
    }

    /// @dev Adds one unit of liquidity in range. The price does not change.
    function _writeObservation(IUniswapV3Pool p) internal {
        int24 tick = _tick(p);
        int24 lower = tick / 60 * 60;
        if (lower > tick) lower -= 60;
        actor.mint(p, lower, lower + 60, 1);
    }

    /// @dev Moves the pool price to `tick`. Positive amounts are paid, negative amounts are received.
    function _moveTo(IUniswapV3Pool p, int24 tick) internal returns (int256 amount0, int256 amount1) {
        (uint160 now_,,,,,,) = p.slot0();
        uint160 target = _limitAt(tick);
        if (target == now_) return (0, 0);
        return actor.swap(p, target < now_, type(int256).max, target);
    }

    function _limitAt(int24 tick) internal pure returns (uint160 r) {
        r = TickMath.getSqrtRatioAtTick(tick);
        if (r <= TickMath.MIN_SQRT_RATIO) r = TickMath.MIN_SQRT_RATIO + 1;
        if (r >= TickMath.MAX_SQRT_RATIO) r = TickMath.MAX_SQRT_RATIO - 1;
    }

    function _tick(IUniswapV3Pool p) internal view returns (int24 tick) {
        (, tick,,,,,) = p.slot0();
    }

    /// @dev A block time of about 1.5 s.
    function _advance(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
        vm.roll(vm.getBlockNumber() + secs * 2 / 3 + 1);
    }

    function _fixture(string memory name) internal view returns (bytes memory) {
        return vm.parseBytes(vm.trim(vm.readFile(string.concat("test/fixtures/", name))));
    }

    function _create(bytes memory code, bytes memory args) internal returns (address a) {
        bytes memory init = bytes.concat(code, args);
        assembly ("memory-safe") {
            a := create(0, add(init, 32), mload(init))
        }
        require(a != address(0), "create failed");
    }
}
