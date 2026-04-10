// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IBondPricing} from "../interfaces/IBondPricing.sol";

contract BondPricing is Ownable, IBondPricing {
    /*
        BondPricing 是债券价格计算器。

        当前实现是教学型简化模型：
        - 先按市场价做折价
        - 再乘一个 control variable 做额外调节

        中文理解：
        - discountBps 决定“比市场价便宜多少”
        - controlVariable 决定债券市场整体紧或松

        在生产级系统里，这里通常会更复杂，
        例如会考虑库存、需求、债券市场热度等动态因子。
    */
    event Noop();

    constructor(address initialOwner) Ownable(initialOwner) {
        emit Noop();
    }

    /// @notice 根据市价、折价和控制变量计算债券价格。
    /// @param 第一个参数当前未使用，预留给未来 quote asset 维度的定价扩展。
    /// @param marketPrice RTK 当前市场价。
    /// @param discountBps 折价比例。
    /// @param controlVariable 额外的全局调节系数。
    /// @return 计算后的债券价格。
    function price(
        address,
        uint256 marketPrice,
        uint256 discountBps,
        uint256 controlVariable
    ) external pure returns (uint256) {
        /*
            简化公式：

                discountedPrice = marketPrice * (1 - discount)
                bondPrice = discountedPrice * controlVariable

            中文解释：
            - 市场价越高，债券基础价越高
            - 折价越大，债券越有吸引力
            - control variable 是一个治理可调的全局旋钮
        */
        uint256 discountedPrice = marketPrice * (10_000 - discountBps) / 10_000;
        if (controlVariable == 0) return discountedPrice;
        return discountedPrice * controlVariable / 1e18;
    }
}
