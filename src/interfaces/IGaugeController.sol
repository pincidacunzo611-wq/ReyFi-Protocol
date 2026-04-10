// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IGaugeController {
    function voteForGaugeWeights(address gauge, uint256 weight) external;
    function checkpoint() external;
    function gaugeRelativeWeight(address gauge) external view returns (uint256);
}
