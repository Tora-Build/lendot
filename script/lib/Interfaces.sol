// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.28;

interface ICreateX {
    /// @dev Coins to send to the constructor and to the first call.
    struct Values {
        uint256 constructorAmount;
        uint256 initCallAmount;
    }

    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address newContract);
    /// @dev Deploys, and calls the new contract with `data` in the same transaction. CreateX is the caller.
    function deployCreate2AndInit(bytes32 salt, bytes memory initCode, bytes memory data, Values memory values)
        external
        payable
        returns (address newContract);
}

interface IWrappedNative {
    function deposit() external payable;
}

interface IMultisig {
    function getThreshold() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
    function nonce() external view returns (uint256);
}

/// @dev The V3 position manager of the DEX. Its names are not changed.
interface IPositionManager {
    /// @dev The real function returns these 12 values. A struct of fixed-size values has the same encoding.
    struct Position {
        uint96 nonce;
        address operator;
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        uint256 feeGrowthInside0LastX128;
        uint256 feeGrowthInside1LastX128;
        uint128 tokensOwed0;
        uint128 tokensOwed1;
    }

    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    struct IncreaseLiquidityParams {
        uint256 tokenId;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    function balanceOf(address owner) external view returns (uint256);
    function tokenOfOwnerByIndex(address owner, uint256 index) external view returns (uint256);
    function positions(uint256 tokenId) external view returns (Position memory);
    function mint(MintParams calldata params)
        external
        payable
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    function increaseLiquidity(IncreaseLiquidityParams calldata params)
        external
        payable
        returns (uint128 liquidity, uint256 amount0, uint256 amount1);
}
