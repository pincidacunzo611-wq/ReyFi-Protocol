// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IRTKToken {
    function mint(address to, uint256 amount) external;
    function burn(uint256 amount) external;
    function setMinter(address minter, bool enabled) external;
    function epochEmission() external view returns (uint256);
    function MAX_SUPPLY() external view returns (uint256);
}
