// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {ILendingPool} from "../interfaces/ILendingPool.sol";

contract LiquidationEngine is Ownable {
    using SafeTransfer for address;

    /*
        LiquidationEngine 是借贷清算入口。

        它的意义不是增加新逻辑，而是把“清算触发”从主池逻辑里拆出来。

        中文理解：
        - LendingPool 负责判断“这个仓位能不能清算”
        - LiquidationEngine 负责“代替清算人把流程串起来”

        这种拆分方便：
        - keeper / bot 接入
        - 主借贷池保持更聚焦
        - 未来扩展不同清算策略
    */
    // lendingPool: 真正执行借贷清算逻辑的主借贷池。
    ILendingPool public immutable lendingPool;

    event LiquidationExecuted(
        address indexed liquidator,
        address indexed borrower,
        address indexed collateralAsset,
        address debtAsset,
        uint256 repayAmount
    );

    constructor(address initialOwner, ILendingPool lendingPool_) Ownable(initialOwner) {
        lendingPool = lendingPool_;
    }

    /// @notice 执行一次借贷清算。
    /// @dev 清算人先把 debtAsset 转给 Engine，Engine 再批准给 LendingPool 去代还债务，最后把收到的抵押物返还给清算人。
    /// @param borrower 被清算用户。
    /// @param collateralAsset 要没收的抵押物资产。
    /// @param debtAsset 要代还的债务资产。
    /// @param repayAmount 本次愿意代还的债务数量。
    function execute(address borrower, address collateralAsset, address debtAsset, uint256 repayAmount) external {
        debtAsset.safeTransferFrom(msg.sender, address(this), repayAmount);
        debtAsset.safeApprove(address(lendingPool), repayAmount);
        lendingPool.liquidate(borrower, collateralAsset, debtAsset, repayAmount);
        collateralAsset.safeTransfer(msg.sender, IERC20Like(collateralAsset).balanceOf(address(this)));

        emit LiquidationExecuted(msg.sender, borrower, collateralAsset, debtAsset, repayAmount);
    }
}

interface IERC20Like {
    function balanceOf(address account) external view returns (uint256);
}
