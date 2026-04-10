// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ILendingPool {
    function supply(address asset, uint256 amount) external;
    function borrow(address asset, uint256 amount) external;
    function repay(address asset, uint256 amount) external;
    function liquidate(address borrower, address collateral, address debt, uint256 amount) external;
    function healthFactor(address user) external view returns (uint256);
    function effectiveBorrowRate(address user, address asset) external view returns (uint256);
}
