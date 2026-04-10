// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IveRTK {
    function lock(uint256 amount, uint256 duration) external returns (uint256 tokenId);
    function increase(uint256 tokenId, uint256 amount) external;
    function extend(uint256 tokenId, uint256 newDuration) external;
    function withdraw(uint256 tokenId) external;
    function boostFactor(address user) external view returns (uint256);
}
