// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IRTKToken} from "../interfaces/IRTKToken.sol";
import {IRewardController} from "../interfaces/IRewardController.sol";

contract RewardController is Ownable, IRewardController {
    /*
        RewardController 负责做一件非常重要的事：
        把“每周总排放”分给不同 gauge。

        数学上这是一个标准的按权重分配问题：

            emission_i = totalEmission * weight_i / totalWeight

        中文解释：
        - 本周一共发多少 RTK，由 RTKToken 的排放曲线决定
        - 每个池子拿多少，由各自权重决定
        - 权重未来可以由治理层动态控制
    */
    /*
        GaugeInfo 是单个奖励池/gauge 的分发配置。
        enabled: 当前是否参与分发。
        weight: 该 gauge 的相对权重，最终拿到的 emission 与它成正比。
    */
    struct GaugeInfo {
        bool enabled;
        uint256 weight;
    }

    // rtk: 被按 epoch 分发出去的奖励代币。
    IRTKToken public immutable rtk;
    // gauges: 所有注册过的 gauge 列表。
    address[] public gauges;
    // gaugeInfo: gauge => 是否启用、权重。
    mapping(address => GaugeInfo) public gaugeInfo;
    // totalWeight: 所有启用 gauge 的权重和。
    uint256 public totalWeight;
    // lastDistributedEpoch: 上一次已完成分发的 epoch 编号。
    uint256 public lastDistributedEpoch;

    event GaugeConfigured(address indexed gauge, uint256 weight, bool enabled);
    event EpochDistributed(uint256 indexed epoch, uint256 emission);

    error EpochAlreadyDistributed();

    /// @notice 初始化奖励控制器。
    /// @param initialOwner owner 地址。
    /// @param rtk_ 奖励代币 RTK 地址。
    constructor(address initialOwner, IRTKToken rtk_) Ownable(initialOwner) {
        rtk = rtk_;
    }

    function configureGauge(address gauge, uint256 weight, bool enabled) external onlyOwner {
        GaugeInfo storage info = gaugeInfo[gauge];
        if (!info.enabled && enabled) gauges.push(gauge);
        totalWeight = totalWeight - info.weight + weight;
        info.weight = weight;
        info.enabled = enabled;
        emit GaugeConfigured(gauge, weight, enabled);
    }

    function distributeEpoch() external {
        /*
            这里的 epoch 是“按周发一次”。

            中文流程：
            1. 读取当前周编号
            2. 防止同一周重复发放
            3. 取出 RTK 当前周排放量
            4. 按各 gauge 权重 mint 对应数量 RTK
        */
        uint256 currentEpoch = block.timestamp / 7 days + 1;
        if (currentEpoch == lastDistributedEpoch) revert EpochAlreadyDistributed();
        lastDistributedEpoch = currentEpoch;

        uint256 emission = rtk.epochEmission();
        uint256 length = gauges.length;
        for (uint256 i = 0; i < length; ++i) {
            address gauge = gauges[i];
            GaugeInfo storage info = gaugeInfo[gauge];
            if (!info.enabled || info.weight == 0 || totalWeight == 0) continue;
            rtk.mint(gauge, emission * info.weight / totalWeight);
        }

        emit EpochDistributed(currentEpoch, emission);
    }

    function gaugeCount() external view returns (uint256) {
        return gauges.length;
    }
}
