// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IOptionsPricing {
    function premium(
        address underlying,
        uint256 spotPrice,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount
    ) external view returns (uint256);
}
