// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IInterestRateModel} from "../interfaces/IInterestRateModel.sol";

contract InterestRateModel is Ownable, IInterestRateModel {
    /*
        这是一个典型的 kink 利率模型。

        中文直觉：
        - 池子很充裕时，借款利率不需要太高
        - 池子快被借空时，利率必须陡增

        因此曲线分两段：
        1. kink 之前，缓慢上升
        2. kink 之后，快速上升
    */
    // RATE_PRECISION: 利率精度，1e18 代表 100%。
    uint256 public constant RATE_PRECISION = 1e18;
    // UTILIZATION_PRECISION: 利用率精度，1e18 代表 100%。
    uint256 public constant UTILIZATION_PRECISION = 1e18;

    // baseRatePerYear: 零利用率时的基础借款利率。
    uint256 public baseRatePerYear;
    // slope1PerYear: kink 之前的利率斜率。
    uint256 public slope1PerYear;
    // slope2PerYear: kink 之后的利率斜率，通常更陡。
    uint256 public slope2PerYear;
    // kink: 利用率拐点。
    uint256 public kink;

    event ParametersUpdated(uint256 baseRatePerYear, uint256 slope1PerYear, uint256 slope2PerYear, uint256 kink);

    constructor(
        address initialOwner,
        uint256 baseRatePerYear_,
        uint256 slope1PerYear_,
        uint256 slope2PerYear_,
        uint256 kink_
    ) Ownable(initialOwner) {
        _setParameters(baseRatePerYear_, slope1PerYear_, slope2PerYear_, kink_);
    }

    /// @notice 更新 kink 利率模型参数。
    /// @param baseRatePerYear_ 基础利率。
    /// @param slope1PerYear_ kink 前斜率。
    /// @param slope2PerYear_ kink 后斜率。
    /// @param kink_ 拐点利用率。
    function setParameters(
        uint256 baseRatePerYear_,
        uint256 slope1PerYear_,
        uint256 slope2PerYear_,
        uint256 kink_
    ) external onlyOwner {
        _setParameters(baseRatePerYear_, slope1PerYear_, slope2PerYear_, kink_);
    }

    /// @notice 根据池子现金和借款量计算当前借款利率。
    /// @param cash 池子里尚未借出的流动性。
    /// @param borrows 已经借出去的总量。
    /// @return 当前借款利率。
    function borrowRate(uint256 cash, uint256 borrows) external view returns (uint256) {
        /*
            利用率：

                utilization = borrows / (cash + borrows)

            分段利率：

                if u <= kink:
                    rate = base + u * slope1

                if u > kink:
                    rate = base + kink*slope1 + (u-kink)*slope2/(1-kink)

            中文解释：
            - slope1 决定平稳阶段借款成本增长速度
            - slope2 决定流动性紧张阶段借款成本增长速度
        */
        if (borrows == 0) return baseRatePerYear;

        uint256 utilization = borrows * UTILIZATION_PRECISION / (cash + borrows);
        if (utilization <= kink) {
            return baseRatePerYear + utilization * slope1PerYear / UTILIZATION_PRECISION;
        }

        uint256 normalRate = baseRatePerYear + kink * slope1PerYear / UTILIZATION_PRECISION;
        uint256 excessUtilization = utilization - kink;
        uint256 excessDenominator = UTILIZATION_PRECISION - kink;
        return normalRate + excessUtilization * slope2PerYear / excessDenominator;
    }

    /// @notice 内部统一更新模型参数。
    /// @param baseRatePerYear_ 基础利率。
    /// @param slope1PerYear_ kink 前斜率。
    /// @param slope2PerYear_ kink 后斜率。
    /// @param kink_ 拐点利用率。
    function _setParameters(
        uint256 baseRatePerYear_,
        uint256 slope1PerYear_,
        uint256 slope2PerYear_,
        uint256 kink_
    ) internal {
        baseRatePerYear = baseRatePerYear_;
        slope1PerYear = slope1PerYear_;
        slope2PerYear = slope2PerYear_;
        kink = kink_;
        emit ParametersUpdated(baseRatePerYear_, slope1PerYear_, slope2PerYear_, kink_);
    }
}
