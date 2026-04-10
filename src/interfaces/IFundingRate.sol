// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IFundingRate {
    function currentRate(address indexToken) external view returns (int256);
    function updateSkew(address indexToken, uint256 longOpenInterest, uint256 shortOpenInterest) external;
}
