// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "../token/ERC20.sol";

contract DebtToken is ERC20 {
    /*
        DebtToken 是“债务凭证”。

        中文理解：
        - 用户借出某资产后，会被 mint 对应数量的 DebtToken
        - 这个 token 不是资产，而是负债记录

        为什么要把负债代币化：
        - 让债务状态显式化
        - 更容易做账户查看、清算和后续扩展

        它和 RToken 对应形成“资产侧 / 负债侧”两套账本。
    */
    // pool: 唯一允许 mint/burn 这个债务凭证的 LendingPool。
    address public immutable pool;
    // underlying: 这个债务凭证对应的底层借款资产。
    address public immutable underlying;

    error NotPool();

    constructor(address pool_, address underlying_, string memory name_, string memory symbol_)
        ERC20(name_, symbol_, 18)
    {
        pool = pool_;
        underlying = underlying_;
    }

    /// @notice 限制只有 LendingPool 能改动债务凭证供应。
    modifier onlyPool() {
        if (msg.sender != pool) revert NotPool();
        _;
    }

    /// @notice 在用户借款时铸造债务凭证。
    /// @param to 接收债务凭证的地址。
    /// @param amount 要铸造的数量。
    function mint(address to, uint256 amount) external onlyPool {
        _mint(to, amount);
    }

    /// @notice 在用户还款时销毁债务凭证。
    /// @param from 被销毁债务凭证的地址。
    /// @param amount 要销毁的数量。
    function burn(address from, uint256 amount) external onlyPool {
        _burn(from, amount);
    }
}
