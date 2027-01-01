// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

import {console} from "forge-std/console.sol";
import {LaunchScript} from "./lib/LaunchScript.sol";
import {IPositionManager} from "./lib/Interfaces.sol";

/// @notice Only when the pool wrote during PreparePool and now needs many more observations. See docs/deploy.md.
/// @dev Each transaction adds a few units of liquidity over the full range, so the pool writes one observation. The
/// pool writes at most once for each block timestamp, so --slow is needed. It sends at most WRITES transactions
/// (500 when it is not set). Run it again until it says that nothing is needed. Normal trades help too.
contract WritePool is LaunchScript {
    struct Amounts {
        uint256 first0;
        uint256 first1;
        uint256 next0;
        uint256 next1;
    }

    /// @dev In the simulation only the first call writes, so the gas estimate of the others is too low.
    uint256 internal constant WRITE_GAS = 500_000;

    function run() external {
        string memory max = vm.envOr("WRITES", string(""));
        execute(loadConfig(), vm.envAddress("DEPLOYER"), bytes(max).length == 0 ? 500 : vm.parseUint(max));
    }

    function execute(Config memory c, address sender, uint256 max) public {
        _checkChain(c);
        uint256 needed = _writesNeeded(c);
        console.log("Writes needed:", needed);
        if (needed == 0) return;
        uint256 count = needed < max ? needed : max;

        IPositionManager nft = IPositionManager(c.positionManager);
        (bool found, uint256 id) = _find(c, nft, sender);
        Amounts memory a = _amounts(c);
        (address token0, address token1) = _sorted(c);
        vm.startBroadcast(sender);
        _pay(c, token0, sender, address(nft), a.first0 + count * a.next0);
        _pay(c, token1, sender, address(nft), a.first1 + count * a.next1);
        if (!found) {
            // The number of the new position is certain only after the transaction. So stop here.
            _mint(c, nft, a, sender);
            console.log("Made a very small position. Run this again for the next writes.");
        } else {
            for (uint256 i; i < count; ++i) {
                nft.increaseLiquidity{gas: WRITE_GAS}(
                    IPositionManager.IncreaseLiquidityParams(id, a.next0, a.next1, 0, 0, type(uint256).max)
                );
            }
            console.log("Transactions in this run:", count);
        }
        vm.stopBroadcast();
    }

    /// @dev One millionth of a token for the position and a very small part of that for each write. A token with few
    /// decimals has a minimum, because an amount of zero writes nothing.
    function _amounts(Config memory c) private pure returns (Amounts memory a) {
        (uint256 base, uint256 quote) = (10 ** uint256(c.baseDecimals), 10 ** uint256(c.quoteDecimals));
        (uint256 one0, uint256 one1) = c.base < c.quote ? (base, quote) : (quote, base);
        a = Amounts(
            _atLeast(one0 / 1e6, 1e4), _atLeast(one1 / 1e6, 1e4), _atLeast(one0 / 1e12, 1), _atLeast(one1 / 1e12, 1)
        );
    }

    function _atLeast(uint256 amount, uint256 min) private pure returns (uint256) {
        return amount < min ? min : amount;
    }

    function _pay(Config memory c, address token, address sender, address spender, uint256 amount) private {
        _getTokens(c, token, sender, amount);
        _allow(token, sender, spender, amount);
    }

    function _mint(Config memory c, IPositionManager nft, Amounts memory a, address sender) private {
        (address token0, address token1) = _sorted(c);
        int24 maxTick = _maxTick(c);
        nft.mint(
            IPositionManager.MintParams({
                token0: token0,
                token1: token1,
                fee: c.poolFee,
                tickLower: -maxTick,
                tickUpper: maxTick,
                amount0Desired: a.first0,
                amount1Desired: a.first1,
                amount0Min: 0,
                amount1Min: 0,
                recipient: sender,
                deadline: type(uint256).max
            })
        );
    }

    /// @dev A full-range position of `sender` in this pool.
    function _find(Config memory c, IPositionManager nft, address sender) private view returns (bool, uint256) {
        (address token0, address token1) = _sorted(c);
        int24 maxTick = _maxTick(c);
        uint256 n = nft.balanceOf(sender);
        for (uint256 i; i < n; ++i) {
            uint256 id = nft.tokenOfOwnerByIndex(sender, i);
            IPositionManager.Position memory p = nft.positions(id);
            if (
                p.token0 == token0 && p.token1 == token1 && p.fee == c.poolFee && p.tickLower == -maxTick
                    && p.tickUpper == maxTick
            ) return (true, id);
        }
        return (false, 0);
    }
}
