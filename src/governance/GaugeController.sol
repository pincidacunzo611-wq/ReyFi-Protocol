// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IGaugeController} from "../interfaces/IGaugeController.sol";

interface IveBalanceLike {
    function balanceOf(address user) external view returns (uint256);
}

interface IRewardGaugeConfigurator {
    function configureGauge(address gauge, uint256 weight, bool enabled) external;
}

contract GaugeController is Ownable, IGaugeController {
    // PRECISION: 相对权重返回值的精度，1e18 = 100%。
    uint256 public constant PRECISION = 1e18;

    /*
        GaugeController 决定“排放往哪里去”，而不是直接发币。

        数学核心：
        - 每个 gauge 有一个权重 weight_i
        - 全部 gauge 权重和为 totalWeight
        - 相对权重 = weight_i / totalWeight

        中文解释：
        这本质上是在决定协议激励资源的资本配置方向。
    */
    /*
        GaugeVote 是某个用户给某个 gauge 的单独投票记录。
        weight: 分配给这个 gauge 的权重值。
        timestamp: 最后一次投票时间。
    */
    struct GaugeVote {
        uint256 weight;
        uint256 timestamp;
    }

    // gauges: 所有注册过的 gauge 列表。
    address[] public gauges;
    // isGauge: 某个地址当前是否被视为有效 gauge。
    mapping(address => bool) public isGauge;
    // gaugeWeight: 每个 gauge 当前累积得到的总权重。
    mapping(address => uint256) public gaugeWeight;
    // userVotes: 用户在某个 gauge 上投了多少权重。
    mapping(address => mapping(address => GaugeVote)) public userVotes;
    // userUsedWeight: 某个用户当前已经分配出去的总权重。
    mapping(address => uint256) public userUsedWeight;

    // veToken: 投票权来源。
    IveBalanceLike public immutable veToken;
    // rewardController: 真正接收 gauge 权重配置并做排放的模块。
    IRewardGaugeConfigurator public rewardController;

    event GaugeAdded(address indexed gauge);
    event GaugeRemoved(address indexed gauge);
    event RewardControllerUpdated(address indexed rewardController);
    event Voted(address indexed voter, address indexed gauge, uint256 weight);
    event Checkpoint(address indexed gauge, uint256 weight);

    error GaugeNotFound();
    error WeightExceeded();

    constructor(address initialOwner, address veToken_, address rewardController_)
        Ownable(initialOwner)
    {
        veToken = IveBalanceLike(veToken_);
        rewardController = IRewardGaugeConfigurator(rewardController_);
    }

    /// @notice 更换下游 RewardController。
    /// @param rewardController_ 新的奖励控制器地址。
    function setRewardController(IRewardGaugeConfigurator rewardController_) external onlyOwner {
        rewardController = rewardController_;
        emit RewardControllerUpdated(address(rewardController_));
    }

    /// @notice 注册一个新的 gauge，使其可以接受投票。
    /// @param gauge 要添加的 gauge 地址。
    function addGauge(address gauge) external onlyOwner {
        if (isGauge[gauge]) return;
        isGauge[gauge] = true;
        gauges.push(gauge);
        rewardController.configureGauge(gauge, gaugeWeight[gauge], true);
        emit GaugeAdded(gauge);
    }

    /// @notice 取消一个 gauge 的活跃状态，并同步到 RewardController。
    /// @param gauge 要移除的 gauge 地址。
    function removeGauge(address gauge) external onlyOwner {
        if (!isGauge[gauge]) revert GaugeNotFound();
        isGauge[gauge] = false;
        rewardController.configureGauge(gauge, 0, false);
        emit GaugeRemoved(gauge);
    }

    /// @notice 给某个 gauge 投票，决定它在排放中的相对权重。
    /// @dev 用户所有 gauge 的权重总和不能超过自己的 ve 投票权。
    /// @param gauge 目标 gauge。
    /// @param weight 想分配给它的权重。
    function voteForGaugeWeights(address gauge, uint256 weight) external {
        if (!isGauge[gauge]) revert GaugeNotFound();

        uint256 veBalance = veToken.balanceOf(msg.sender);
        GaugeVote storage previousVote = userVotes[msg.sender][gauge];
        uint256 used = userUsedWeight[msg.sender] - previousVote.weight + weight;
        if (used > veBalance) revert WeightExceeded();

        userUsedWeight[msg.sender] = used;
        gaugeWeight[gauge] = gaugeWeight[gauge] - previousVote.weight + weight;
        previousVote.weight = weight;
        previousVote.timestamp = block.timestamp;

        emit Voted(msg.sender, gauge, weight);
    }

    /// @notice 把当前所有 gauge 权重同步到 RewardController。
    /// @dev 这相当于把治理层的投票结果“落地”为奖励层的实际配置。
    function checkpoint() external {
        uint256 length = gauges.length;
        for (uint256 i = 0; i < length; ++i) {
            address gauge = gauges[i];
            if (!isGauge[gauge]) continue;
            rewardController.configureGauge(gauge, gaugeWeight[gauge], gaugeWeight[gauge] != 0);
            emit Checkpoint(gauge, gaugeWeight[gauge]);
        }
    }

    /// @notice 计算某个 gauge 当前占全部权重的比例。
    /// @param gauge 要查询的 gauge。
    /// @return 该 gauge 的相对权重，精度为 1e18。
    function gaugeRelativeWeight(address gauge) external view returns (uint256) {
        if (!isGauge[gauge]) return 0;

        uint256 totalWeight;
        uint256 length = gauges.length;
        for (uint256 i = 0; i < length; ++i) {
            if (!isGauge[gauges[i]]) continue;
            totalWeight += gaugeWeight[gauges[i]];
        }
        if (totalWeight == 0) return 0;
        return gaugeWeight[gauge] * PRECISION / totalWeight;
    }

    /// @notice 返回当前记录的 gauge 数量。
    /// @return gauge 总数。
    function gaugesLength() external view returns (uint256) {
        return gauges.length;
    }
}
