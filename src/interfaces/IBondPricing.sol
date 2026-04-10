// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IBondPricing {
    function price(
        address quoteAsset,
        uint256 marketPrice,
        uint256 discountBps,
        uint256 controlVariable
    ) external pure returns (uint256);
}
