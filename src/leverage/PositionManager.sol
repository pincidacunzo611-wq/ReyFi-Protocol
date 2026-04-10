// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";

contract PositionManager is Ownable {
    /*
        PositionManager 是杠杆仓位注册表。

        它不做价格计算，不做 swap，不做借贷，只做：
        - 创建仓位记录
        - 更新仓位记录
        - 关闭仓位记录

        中文理解：
        这是一种典型的“状态登记”和“业务执行”解耦设计。
        LeverageManager 负责业务流程，PositionManager 负责仓位档案。
    */
    /*
        Position 是一个杠杆仓位的静态档案。
        owner: 仓位所有者。
        collateralAsset: 保证金币种。
        debtAsset: 借来的币种。
        targetAsset: 最终想放大的目标资产。
        collateralAmount: 当前保证金数量。
        borrowedAmount: 当前未偿还债务数量。
        targetAmount: 当前记录的目标资产数量。
        leverage: 建仓时设置的杠杆倍数。
        open: 仓位是否仍处于打开状态。
    */
    struct Position {
        address owner;
        address collateralAsset;
        address debtAsset;
        address targetAsset;
        uint256 collateralAmount;
        uint256 borrowedAmount;
        uint256 targetAmount;
        uint256 leverage;
        bool open;
    }

    // nextPositionId: 下一个仓位编号。
    uint256 public nextPositionId;
    // positions: 仓位编号 => 仓位详情。
    mapping(uint256 => Position) public positions;
    // userPositions: 用户名下有哪些仓位编号。
    mapping(address => uint256[]) internal userPositions;
    // authorizedManagers: 哪些管理器合约可以创建/更新仓位。
    mapping(address => bool) public authorizedManagers;

    event ManagerUpdated(address indexed manager, bool authorized);
    event PositionCreated(
        uint256 indexed positionId,
        address indexed owner,
        address collateralAsset,
        address debtAsset,
        address targetAsset,
        uint256 collateralAmount,
        uint256 borrowedAmount,
        uint256 targetAmount,
        uint256 leverage
    );
    event PositionMarginAdded(uint256 indexed positionId, uint256 amount);
    event PositionReduced(uint256 indexed positionId, uint256 collateralAmount, uint256 borrowedAmount, uint256 targetAmount);
    event PositionClosed(uint256 indexed positionId);

    error Unauthorized();
    error PositionNotOpen();

    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice 限制只有被授权的管理器能改动仓位账本。
    modifier onlyAuthorized() {
        if (!authorizedManagers[msg.sender]) revert Unauthorized();
        _;
    }

    /// @notice 设置某个地址是否能管理杠杆仓位。
    /// @param manager 管理器地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setManager(address manager, bool authorized) external onlyOwner {
        authorizedManagers[manager] = authorized;
        emit ManagerUpdated(manager, authorized);
    }

    /// @notice 创建一个新的杠杆仓位记录。
    /// @param owner_ 仓位所有者。
    /// @param collateralAsset 保证金币种。
    /// @param debtAsset 借入币种。
    /// @param targetAsset 目标放大资产。
    /// @param collateralAmount 保证金数量。
    /// @param borrowedAmount 借款数量。
    /// @param targetAmount 目标资产数量。
    /// @param leverage 杠杆倍数。
    /// @return positionId 新仓位编号。
    function createPosition(
        address owner_,
        address collateralAsset,
        address debtAsset,
        address targetAsset,
        uint256 collateralAmount,
        uint256 borrowedAmount,
        uint256 targetAmount,
        uint256 leverage
    ) external onlyAuthorized returns (uint256 positionId) {
        /*
            这里记录的是一个组合型仓位：
            - collateralAsset：用户拿什么做保证金
            - debtAsset：协议借给用户什么资产
            - targetAsset：借来的钱最终换成了什么敞口

            中文理解：
            一个杠杆仓位本质上是“保证金 + 负债 + 目标资产风险暴露”的组合记录。
        */
        positionId = ++nextPositionId;
        positions[positionId] = Position({
            owner: owner_,
            collateralAsset: collateralAsset,
            debtAsset: debtAsset,
            targetAsset: targetAsset,
            collateralAmount: collateralAmount,
            borrowedAmount: borrowedAmount,
            targetAmount: targetAmount,
            leverage: leverage,
            open: true
        });
        userPositions[owner_].push(positionId);

        emit PositionCreated(
            positionId,
            owner_,
            collateralAsset,
            debtAsset,
            targetAsset,
            collateralAmount,
            borrowedAmount,
            targetAmount,
            leverage
        );
    }

    /// @notice 给仓位的 collateralAmount 追加保证金。
    /// @param positionId 仓位编号。
    /// @param amount 追加数量。
    function addMargin(uint256 positionId, uint256 amount) external onlyAuthorized {
        Position storage position = _requireOpen(positionId);
        position.collateralAmount += amount;
        emit PositionMarginAdded(positionId, amount);
    }

    /// @notice 批量更新仓位的三项核心数量字段。
    /// @param positionId 仓位编号。
    /// @param collateralAmount 新的保证金数量。
    /// @param borrowedAmount 新的债务数量。
    /// @param targetAmount 新的目标资产数量。
    function reducePosition(
        uint256 positionId,
        uint256 collateralAmount,
        uint256 borrowedAmount,
        uint256 targetAmount
    ) external onlyAuthorized {
        Position storage position = _requireOpen(positionId);
        position.collateralAmount = collateralAmount;
        position.borrowedAmount = borrowedAmount;
        position.targetAmount = targetAmount;
        emit PositionReduced(positionId, collateralAmount, borrowedAmount, targetAmount);
    }

    /// @notice 把仓位标记为关闭状态。
    /// @param positionId 仓位编号。
    function closePosition(uint256 positionId) external onlyAuthorized {
        Position storage position = _requireOpen(positionId);
        position.open = false;
        emit PositionClosed(positionId);
    }

    /// @notice 获取某个用户全部仓位编号。
    /// @param user 用户地址。
    /// @return 仓位编号数组。
    function getUserPositions(address user) external view returns (uint256[] memory) {
        return userPositions[user];
    }

    /// @notice 获取某个仓位详情。
    /// @param positionId 仓位编号。
    /// @return 对应仓位结构体。
    function getPosition(uint256 positionId) external view returns (Position memory) {
        return positions[positionId];
    }

    /// @notice 校验仓位仍然处于打开状态。
    /// @param positionId 仓位编号。
    /// @return position 对应仓位存储引用。
    function _requireOpen(uint256 positionId) internal view returns (Position storage position) {
        position = positions[positionId];
        if (!position.open) revert PositionNotOpen();
    }
}
