// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ICoreVault {
    function deposit(address asset, uint256 amount) external returns (uint256 shares);
    function withdraw(address asset, uint256 shares) external returns (uint256 amount);
    function allocateToModule(address module, address asset, uint256 amount) external;
    function returnFromModule(address module, address asset, uint256 amount) external;
    function utilizationRate(address asset) external view returns (uint256);
}
