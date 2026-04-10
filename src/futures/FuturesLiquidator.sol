// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IPerpetualMarket} from "../interfaces/IPerpetualMarket.sol";

contract FuturesLiquidator is Ownable {
    /*
        FuturesLiquidator 是永续市场的 keeper 入口。

        中文理解：
        - PerpetualMarket 定义了什么仓位可以被清算
        - FuturesLiquidator 定义了谁可以代表系统触发清算

        这是一个常见的生产化设计：
        风险判断在主市场，执行权限在清算入口。
    */
    // perpetualMarket: 真正执行清算逻辑的永续市场。
    IPerpetualMarket public immutable perpetualMarket;
    // keepers: 被允许触发清算的 keeper 列表。
    mapping(address => bool) public keepers;

    event KeeperUpdated(address indexed keeper, bool authorized);
    event PositionLiquidated(address indexed account, bytes32 indexed positionKey, address indexed executor);

    error Unauthorized();

    constructor(address initialOwner, IPerpetualMarket perpetualMarket_) Ownable(initialOwner) {
        perpetualMarket = perpetualMarket_;
    }

    /// @notice 只允许 keeper 或 owner 触发清算。
    modifier onlyKeeper() {
        if (!keepers[msg.sender] && msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @notice 设置 keeper 权限。
    /// @param keeper keeper 地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setKeeper(address keeper, bool authorized) external onlyOwner {
        keepers[keeper] = authorized;
        emit KeeperUpdated(keeper, authorized);
    }

    /// @notice 触发一个永续仓位清算。
    /// @param account 仓位所有者。
    /// @param positionKey 仓位 key。
    function liquidate(address account, bytes32 positionKey) external onlyKeeper {
        perpetualMarket.liquidatePosition(account, positionKey);
        emit PositionLiquidated(account, positionKey, msg.sender);
    }
}
