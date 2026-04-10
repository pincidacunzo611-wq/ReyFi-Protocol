// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IInterestRateModel {
    function borrowRate(uint256 cash, uint256 borrows) external view returns (uint256);
}
