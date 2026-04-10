// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";

contract Timelock is Ownable {
    /*
        Timelock 的核心意义不是“技术上延迟一下”，
        而是给协议用户一个治理缓冲期。

        中文直觉：
        - 提案通过 ≠ 立刻执行
        - 用户应当有时间看到即将发生的参数变化
        - 如果风险过大，用户至少还有退出时间
    */
    // minDelay: 一个提案从排队到允许执行至少要等待多久。
    uint256 public immutable minDelay;
    // proposers: 哪些地址可以把操作排进时间锁。
    mapping(address => bool) public proposers;
    // executors: 哪些地址可以在延迟后执行操作。
    mapping(address => bool) public executors;
    // queuedAt: operationId => 允许执行的最早时间。
    mapping(bytes32 => uint256) public queuedAt;

    event ProposerUpdated(address indexed proposer, bool allowed);
    event ExecutorUpdated(address indexed executor, bool allowed);
    event OperationQueued(bytes32 indexed operationId, address indexed target, uint256 value, bytes data, uint256 executeAt);
    event OperationExecuted(bytes32 indexed operationId, address indexed target, uint256 value, bytes data);
    event OperationCancelled(bytes32 indexed operationId);

    error Unauthorized();
    error OperationNotReady();
    error OperationAlreadyQueued();
    error OperationNotQueued();

    constructor(address initialOwner, uint256 minDelay_) Ownable(initialOwner) {
        minDelay = minDelay_;
    }

    /// @notice 只允许 proposer 或 owner 排队操作。
    modifier onlyProposer() {
        if (!proposers[msg.sender] && msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @notice 只允许 executor 或 owner 执行操作。
    modifier onlyExecutor() {
        if (!executors[msg.sender] && msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @notice 设置 proposer 权限。
    /// @param proposer proposer 地址。
    /// @param allowed true 表示授权，false 表示撤销。
    function setProposer(address proposer, bool allowed) external onlyOwner {
        proposers[proposer] = allowed;
        emit ProposerUpdated(proposer, allowed);
    }

    /// @notice 设置 executor 权限。
    /// @param executor executor 地址。
    /// @param allowed true 表示授权，false 表示撤销。
    function setExecutor(address executor, bool allowed) external onlyOwner {
        executors[executor] = allowed;
        emit ExecutorUpdated(executor, allowed);
    }

    /// @notice 计算一个时间锁操作的唯一 id。
    /// @param target 目标合约。
    /// @param value 调用附带的 ETH。
    /// @param data 调用数据。
    /// @param salt 额外盐值，用来避免不同提案冲突。
    /// @return 操作哈希。
    function hashOperation(address target, uint256 value, bytes calldata data, bytes32 salt)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(target, value, data, salt));
    }

    /// @notice 把一个未来操作排进时间锁队列。
    /// @param target 目标合约。
    /// @param value 调用附带的 ETH。
    /// @param data 调用数据。
    /// @param salt 额外盐值。
    /// @return operationId 新排队的操作 id。
    function queue(address target, uint256 value, bytes calldata data, bytes32 salt)
        external
        onlyProposer
        returns (bytes32 operationId)
    {
        operationId = hashOperation(target, value, data, salt);
        if (queuedAt[operationId] != 0) revert OperationAlreadyQueued();
        queuedAt[operationId] = block.timestamp + minDelay;
        emit OperationQueued(operationId, target, value, data, queuedAt[operationId]);
    }

    /// @notice 执行一个已经过了等待期的时间锁操作。
    /// @param target 目标合约。
    /// @param value 调用附带的 ETH。
    /// @param data 调用数据。
    /// @param salt 额外盐值。
    /// @return result 目标合约返回的数据。
    function execute(address target, uint256 value, bytes calldata data, bytes32 salt)
        external
        payable
        onlyExecutor
        returns (bytes memory result)
    {
        bytes32 operationId = hashOperation(target, value, data, salt);
        uint256 executeAt = queuedAt[operationId];
        if (executeAt == 0) revert OperationNotQueued();
        if (block.timestamp < executeAt) revert OperationNotReady();

        delete queuedAt[operationId];
        (bool success, bytes memory returndata) = target.call{value: value}(data);
        require(success, "TIMELOCK_EXECUTION_FAILED");

        emit OperationExecuted(operationId, target, value, data);
        return returndata;
    }

    /// @notice 取消一个已经排队但尚未执行的操作。
    /// @param operationId 要取消的操作 id。
    function cancel(bytes32 operationId) external onlyProposer {
        if (queuedAt[operationId] == 0) revert OperationNotQueued();
        delete queuedAt[operationId];
        emit OperationCancelled(operationId);
    }
}
