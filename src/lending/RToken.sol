// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "../token/ERC20.sol";

contract RToken is ERC20 {
    /*
        RToken 是“存款凭证”。

        中文理解：
        - 用户往 LendingPool 里 supply 某资产
        - Pool 给用户 mint 对应数量的 RToken

        它表示的不是一个独立资产类别，而是：
        “你在某个借贷市场里的供给头寸证明”

        为什么单独发一个 token：
        - 前端和外部模块能更方便识别用户头寸
        - 后续可扩展成带利息增长的 aToken 风格模型
    */
    // pool: 唯一允许 mint/burn 这个凭证的 LendingPool。
    address public immutable pool;
    // underlying: 这个存款凭证对应的底层资产，例如 USDC。
    address public immutable underlying;

    error NotPool();

    constructor(address pool_, address underlying_, string memory name_, string memory symbol_)
        ERC20(name_, symbol_, 18)
    {
        pool = pool_;
        underlying = underlying_;
    }

    /// @notice 限制只有 LendingPool 可以改动 RToken 供应。
    modifier onlyPool() {
        if (msg.sender != pool) revert NotPool();
        _;
    }

    /// @notice 给存款人铸造存款凭证。
    /// @param to 接收凭证的地址。
    /// @param amount 要铸造的凭证数量。
    function mint(address to, uint256 amount) external onlyPool {
        _mint(to, amount);
    }

    /// @notice 在用户赎回底层资产时销毁对应凭证。
    /// @param from 被销毁凭证的地址。
    /// @param amount 要销毁的数量。
    function burn(address from, uint256 amount) external onlyPool {
        _burn(from, amount);
    }
}
