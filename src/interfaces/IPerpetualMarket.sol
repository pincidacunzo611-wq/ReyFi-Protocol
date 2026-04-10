// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPerpetualMarket {
    function openPosition(
        address indexToken,
        address collateral,
        uint256 collateralAmount,
        uint256 sizeDelta,
        bool isLong,
        uint256 acceptablePrice
    ) external returns (bytes32 positionKey);

    function closePosition(bytes32 positionKey, uint256 sizeDelta, uint256 acceptablePrice) external;
    function liquidatePosition(address account, bytes32 positionKey) external;
    function fundingRate(address indexToken) external view returns (int256);
}
