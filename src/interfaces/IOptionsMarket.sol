// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IOptionsMarket {
    function buyOption(
        address underlying,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount,
        address settlementAsset
    ) external returns (uint256 optionId);

    function exerciseOption(uint256 optionId) external;
    function settleExpired(uint256 optionId) external;
    function premium(
        address underlying,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount
    ) external view returns (uint256);
}
