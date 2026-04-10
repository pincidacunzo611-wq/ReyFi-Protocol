// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";

contract LPStaking is Ownable {
    using SafeTransfer for address;

    /*
        这是纯多池版本的 LPStaking。

        设计目标：
        1. 一个合约统一管理多个 LP 奖励池。
        2. 所有用户操作都显式传入 poolId。
        3. 每个池子独立维护自己的质押总量、奖励速率和结算进度。

        这份合约不再保留旧的单池兼容接口，调用方必须显式指定 poolId。
    */

    struct PoolInfo {
        address stakingToken;
        uint256 rewardRate;
        uint256 periodFinish;
        uint256 lastUpdateTime;
        uint256 rewardPerTokenStored;
        uint256 totalSupply;
        bool exists;
    }

    // 整个合约统一发放的奖励代币，例如 RTK。
    address public immutable rewardToken;

    // 当前已注册的池子数量，poolId 从 0 开始递增。
    uint256 public poolCount;

    // poolId => 池子的全局配置与奖励状态。
    mapping(uint256 => PoolInfo) public pools;

    // stakingToken => poolId。
    // 一个 LP token 只能对应一个池子，避免重复建池导致记账冲突。
    mapping(address => uint256) public poolIdByToken;

    // poolId => user => 用户在该池子里的质押数量。
    mapping(uint256 => mapping(address => uint256)) public balanceOf;

    // poolId => user => 用户上一次结算时看到的 rewardPerToken。
    mapping(uint256 => mapping(address => uint256)) public userRewardPerTokenPaid;

    // poolId => user => 用户已经累计但尚未领取的奖励。
    mapping(uint256 => mapping(address => uint256)) public rewards;

    event PoolAdded(uint256 indexed poolId, address indexed stakingToken);
    event Staked(uint256 indexed poolId, address indexed user, uint256 amount);
    event Withdrawn(uint256 indexed poolId, address indexed user, uint256 amount);
    event RewardPaid(uint256 indexed poolId, address indexed user, uint256 reward);
    event RewardAdded(uint256 indexed poolId, uint256 reward, uint256 duration);

    error PoolNotFound();
    error PoolAlreadyExists();
    error ZeroAmount();

    constructor(address initialOwner, address initialStakingToken, address rewardToken_) Ownable(initialOwner) {
        if (initialStakingToken == address(0) || rewardToken_ == address(0)) revert ZeroAddress();
        rewardToken = rewardToken_;

        // 部署时先注册一个初始池，作为 pool 0。
        _addPool(initialStakingToken);
    }

    // owner 新增一个 LP 池。
    // 注册成功后返回新的 poolId，后续所有操作都通过该 poolId 显式访问。
    function addPool(address stakingToken_) external onlyOwner returns (uint256 poolId) {
        if (stakingToken_ == address(0)) revert ZeroAddress();
        if (poolCount != 0 && pools[poolIdByToken[stakingToken_]].stakingToken == stakingToken_) {
            revert PoolAlreadyExists();
        }
        poolId = _addPool(stakingToken_);
    }

    function stake(uint256 poolId, uint256 amount) public updateReward(poolId, msg.sender) {
        if (amount == 0) revert ZeroAmount();

        PoolInfo storage pool = _requirePool(poolId);
        pool.totalSupply += amount;
        balanceOf[poolId][msg.sender] += amount;

        // 先更新账本，再把 LP token 从用户转入合约。
        pool.stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        emit Staked(poolId, msg.sender, amount);
    }

    function withdraw(uint256 poolId, uint256 amount) public updateReward(poolId, msg.sender) {
        if (amount == 0) revert ZeroAmount();

        PoolInfo storage pool = _requirePool(poolId);
        balanceOf[poolId][msg.sender] -= amount;
        pool.totalSupply -= amount;

        pool.stakingToken.safeTransfer(msg.sender, amount);
        emit Withdrawn(poolId, msg.sender, amount);
    }

    function getReward(uint256 poolId) public updateReward(poolId, msg.sender) {
        uint256 reward = rewards[poolId][msg.sender];
        if (reward == 0) return;

        rewards[poolId][msg.sender] = 0;
        rewardToken.safeTransfer(msg.sender, reward);
        emit RewardPaid(poolId, msg.sender, reward);
    }

    function exit(uint256 poolId) external {
        withdraw(poolId, balanceOf[poolId][msg.sender]);
        getReward(poolId);
    }

    // 给指定池子开启一轮新的奖励发放。
    // 如果上一轮还没结束，会把剩余未发完的奖励并入新一轮继续线性发放。
    function notifyRewardAmount(uint256 poolId, uint256 reward, uint256 duration)
        external
        onlyOwner
        updateReward(poolId, address(0))
    {
        if (duration == 0) revert ZeroAmount();

        PoolInfo storage pool = _requirePool(poolId);

        if (block.timestamp >= pool.periodFinish) {
            pool.rewardRate = reward / duration;
        } else {
            uint256 remaining = pool.periodFinish - block.timestamp;
            uint256 leftover = remaining * pool.rewardRate;
            pool.rewardRate = (reward + leftover) / duration;
        }

        pool.lastUpdateTime = block.timestamp;
        pool.periodFinish = block.timestamp + duration;

        // 奖励代币从 owner 转入本合约，确保后续领取时有真实余额可发。
        rewardToken.safeTransferFrom(msg.sender, address(this), reward);
        emit RewardAdded(poolId, reward, duration);
    }

    // 返回这个池子的奖励最多能累计到哪个时间点。
    function lastTimeRewardApplicable(uint256 poolId) public view returns (uint256) {
        PoolInfo storage pool = _requirePool(poolId);
        return block.timestamp < pool.periodFinish ? block.timestamp : pool.periodFinish;
    }

    // 返回“每 1 个质押单位到当前为止累计应得多少奖励”。
    function rewardPerToken(uint256 poolId) public view returns (uint256) {
        PoolInfo storage pool = _requirePool(poolId);
        if (pool.totalSupply == 0) return pool.rewardPerTokenStored;

        return pool.rewardPerTokenStored
            + (lastTimeRewardApplicable(poolId) - pool.lastUpdateTime) * pool.rewardRate * 1e18 / pool.totalSupply;
    }

    // 返回某个用户在指定池子里当前累计可得的奖励。
    function earned(uint256 poolId, address account) public view returns (uint256) {
        return balanceOf[poolId][account] * (rewardPerToken(poolId) - userRewardPerTokenPaid[poolId][account]) / 1e18
            + rewards[poolId][account];
    }

    modifier updateReward(uint256 poolId, address account) {
        _updateReward(poolId, account);
        _;
    }

    function _updateReward(uint256 poolId, address account) internal {
        PoolInfo storage pool = _requirePool(poolId);

        // 先推进池子的全局奖励进度。
        pool.rewardPerTokenStored = rewardPerToken(poolId);
        pool.lastUpdateTime = lastTimeRewardApplicable(poolId);

        // 再把某个用户新增应得的奖励结算到 rewards 映射里。
        if (account != address(0)) {
            rewards[poolId][account] = earned(poolId, account);
            userRewardPerTokenPaid[poolId][account] = pool.rewardPerTokenStored;
        }
    }

    function _addPool(address stakingToken_) internal returns (uint256 poolId) {
        poolId = poolCount;
        pools[poolId] = PoolInfo({
            stakingToken: stakingToken_,
            rewardRate: 0,
            periodFinish: 0,
            lastUpdateTime: 0,
            rewardPerTokenStored: 0,
            totalSupply: 0,
            exists: true
        });

        poolIdByToken[stakingToken_] = poolId;
        poolCount = poolId + 1;
        emit PoolAdded(poolId, stakingToken_);
    }

    function _requirePool(uint256 poolId) internal view returns (PoolInfo storage pool) {
        pool = pools[poolId];
        if (!pool.exists) revert PoolNotFound();
    }
}