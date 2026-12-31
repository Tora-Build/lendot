// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ISwapRouter} from "@uniswap/v3-periphery/contracts/interfaces/ISwapRouter.sol";
import {IMorpho, MarketParams} from "morpho-blue/src/interfaces/IMorpho.sol";
import {IMorphoLiquidateCallback} from "morpho-blue/src/interfaces/IMorphoCallbacks.sol";

/// @title Liquidator
/// @notice Liquidates a Morpho Blue position with no capital. It sells the seized collateral on the DEX, repays the
/// loan and sends the profit to a fixed address.
/// @dev Based on `LiquidationSnippets` of Morpho. It has no owner and no storage. Anyone can call it, because the
/// profit always goes to `RECIPIENT`. Between two calls it holds no tokens and gives no allowance, so there is
/// nothing to take from it. If `RECIPIENT` cannot receive the tokens, each call reverts.
contract Liquidator is IMorphoLiquidateCallback {
    using SafeERC20 for IERC20;

    IMorpho public immutable MORPHO;
    ISwapRouter public immutable ROUTER;
    /// @notice Gets all the profit.
    address public immutable RECIPIENT;

    /// @dev True only while `liquidate` runs.
    bool private transient active;

    error ZeroRecipient();
    error Reentered();
    error UnexpectedCallback();
    /// @param received Loan tokens from the sale of the collateral.
    /// @param required Loan tokens to repay, plus the minimum profit.
    error ProfitTooLow(uint256 received, uint256 required);

    constructor(IMorpho morpho, ISwapRouter router, address recipient) {
        if (recipient == address(0)) revert ZeroRecipient();
        MORPHO = morpho;
        ROUTER = router;
        RECIPIENT = recipient;
    }

    /// @notice Liquidates all or a part of a position. One of `seizedAssets` and `repaidShares` must be zero.
    /// @param marketParams The Morpho Blue market.
    /// @param borrower The owner of the position.
    /// @param seizedAssets The collateral to seize. Use all of it when the position has bad debt.
    /// @param repaidShares The borrow shares to repay.
    /// @param poolFee The fee of the DEX pool for the sale.
    /// @param minProfit The smallest profit, in loan tokens. It also limits the slippage of the sale.
    /// @return seized The collateral seized.
    /// @return repaid The loan tokens repaid.
    /// @return profit The loan tokens sent to `RECIPIENT`.
    function liquidate(
        MarketParams calldata marketParams,
        address borrower,
        uint256 seizedAssets,
        uint256 repaidShares,
        uint24 poolFee,
        uint256 minProfit
    ) external returns (uint256 seized, uint256 repaid, uint256 profit) {
        if (active) revert Reentered();
        active = true;

        // `active` is the lock. It must stay true during the call.
        // forge-lint: disable-next-item(reentrancy-no-eth)
        (seized, repaid) = MORPHO.liquidate(
            marketParams,
            borrower,
            seizedAssets,
            repaidShares,
            abi.encode(marketParams.collateralToken, marketParams.loanToken, poolFee, minProfit)
        );

        profit = _sweep(marketParams.loanToken);
        // Collateral stays here only if the pool was empty before it bought everything.
        _sweep(marketParams.collateralToken);

        active = false;
    }

    /// @inheritdoc IMorphoLiquidateCallback
    /// @dev Morpho has sent the collateral. After this call it takes `repaidAssets` of the loan token.
    function onMorphoLiquidate(uint256 repaidAssets, bytes calldata data) external {
        if (msg.sender != address(MORPHO) || !active) revert UnexpectedCallback();

        (address collateralToken, address loanToken, uint24 poolFee, uint256 minProfit) =
            abi.decode(data, (address, address, uint24, uint256));

        uint256 amountIn = IERC20(collateralToken).balanceOf(address(this));
        IERC20(collateralToken).forceApprove(address(ROUTER), amountIn);
        uint256 received = ROUTER.exactInputSingle(
            ISwapRouter.ExactInputSingleParams({
                tokenIn: collateralToken,
                tokenOut: loanToken,
                fee: poolFee,
                recipient: address(this),
                deadline: block.timestamp,
                amountIn: amountIn,
                // The check below is stricter and its error shows the numbers.
                amountOutMinimum: 0,
                sqrtPriceLimitX96: 0
            })
        );
        IERC20(collateralToken).forceApprove(address(ROUTER), 0);

        uint256 required = repaidAssets + minProfit;
        if (received < required) revert ProfitTooLow(received, required);

        // Morpho takes exactly this amount, so no allowance is left.
        IERC20(loanToken).forceApprove(address(MORPHO), repaidAssets);
    }

    function _sweep(address token) private returns (uint256 amount) {
        amount = IERC20(token).balanceOf(address(this));
        if (amount > 0) IERC20(token).safeTransfer(RECIPIENT, amount);
    }
}
