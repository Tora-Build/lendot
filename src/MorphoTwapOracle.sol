// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.28;

import {IOracle} from "morpho-blue/src/interfaces/IOracle.sol";
import {IPriceOracle} from "euler-price-oracle/interfaces/IPriceOracle.sol";

/// @title MorphoTwapOracle
/// @notice Gives the price of an Euler price oracle in the format that Morpho Blue reads.
/// @dev Immutable. It has no owner, no storage and no way to change the price source.
/// Morpho Blue wants the value of 1 base unit of collateral, in base units of the loan token, scaled by 1e36.
/// A quote for 1e36 base units of collateral is that number, for any token decimals.
/// 1e36 fits in the uint128 input limit of the Euler `UniswapV3Oracle`.
/// `price` reverts when the pool history is shorter than the TWAP window. Then Morpho Blue stops borrow, withdraw
/// of collateral and liquidation. Supply, repay and withdraw of the loan token still work.
contract MorphoTwapOracle is IOracle {
    uint256 internal constant ORACLE_PRICE_SCALE = 1e36;

    /// @notice The price source.
    IPriceOracle public immutable SOURCE;
    /// @notice The collateral token of the Morpho Blue market.
    address public immutable COLLATERAL_TOKEN;
    /// @notice The loan token of the Morpho Blue market.
    address public immutable LOAN_TOKEN;

    error ZeroPrice();

    /// @dev Reverts if the source cannot price the pair now, so a bad setup cannot be deployed.
    constructor(address source, address collateralToken, address loanToken) {
        SOURCE = IPriceOracle(source);
        COLLATERAL_TOKEN = collateralToken;
        LOAN_TOKEN = loanToken;
        if (IPriceOracle(source).getQuote(ORACLE_PRICE_SCALE, collateralToken, loanToken) == 0) revert ZeroPrice();
    }

    /// @inheritdoc IOracle
    function price() external view returns (uint256) {
        return SOURCE.getQuote(ORACLE_PRICE_SCALE, COLLATERAL_TOKEN, LOAN_TOKEN);
    }
}
