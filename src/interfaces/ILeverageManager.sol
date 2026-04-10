// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ILeverageManager {
    function openPosition(
        address collateral,
        address targetAsset,
        uint256 collateralAmount,
        uint256 leverage,
        uint256 minTargetAmount
    ) external returns (uint256 positionId);

    function closePosition(uint256 positionId, uint256 minReturnAmount) external;
    function addMargin(uint256 positionId, uint256 amount) external;
    function liquidatePosition(uint256 positionId) external;
}
