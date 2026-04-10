// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IBondDepository {
    function purchase(uint256 bondId, uint256 amount, uint256 maxPrice)
        external
        returns (uint256 payout, uint256 vestingEnd);

    function redeem(address user) external returns (uint256 rtkAmount);
    function bondPrice(uint256 bondId) external view returns (uint256);
    function bondDiscount(uint256 bondId) external view returns (uint256);
}
