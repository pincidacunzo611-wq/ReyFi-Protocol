// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {PositionManager} from "../leverage/PositionManager.sol";
import {PerpetualMarket} from "../futures/PerpetualMarket.sol";
import {OptionsMarket} from "../options/OptionsMarket.sol";
import {LendingPool} from "../lending/LendingPool.sol";

contract PositionViewer {
    /*
        PositionViewer 是典型的只读聚合层。

        前端真正需要的通常不是几十个原始 storage，而是：
        - 用户总共多少仓位
        - 每个仓位当前状态如何
        - 借贷账户总体风险如何

        因此 Viewer 的价值在于“把协议状态翻译成前端可直接消费的数据结构”。
    */
    // leveragePositionManager: 杠杆仓位数据来源。
    PositionManager public immutable leveragePositionManager;
    // perpetualMarket: 永续仓位数据来源。
    PerpetualMarket public immutable perpetualMarket;
    // optionsMarket: 期权持仓数据来源。
    OptionsMarket public immutable optionsMarket;
    // lendingPool: 借贷账户摘要来源。
    LendingPool public immutable lendingPool;

    /*
        LeveragePositionView 是给前端直接使用的杠杆仓位视图。
        positionId: 仓位编号。
        position: 对应的仓位详情。
    */
    struct LeveragePositionView {
        uint256 positionId;
        PositionManager.Position position;
    }

    /*
        PerpetualPositionView 是给前端直接使用的永续仓位视图。
        positionKey: 仓位 key。
        position: 仓位详情。
        healthFactor: 当前健康度。
    */
    struct PerpetualPositionView {
        bytes32 positionKey;
        PerpetualMarket.Position position;
        uint256 healthFactor;
    }

    /*
        AccountSummary 是一个聚合摘要。
        collateralValue: 借贷账户抵押价值。
        borrowValue: 借贷账户债务价值。
        lendingHealthFactor: 借贷健康度。
        leveragePositions/perpetualPositions/optionPositions: 三类仓位数量。
    */
    struct AccountSummary {
        uint256 collateralValue;
        uint256 borrowValue;
        uint256 lendingHealthFactor;
        uint256 leveragePositions;
        uint256 perpetualPositions;
        uint256 optionPositions;
    }

    constructor(
        PositionManager leveragePositionManager_,
        PerpetualMarket perpetualMarket_,
        OptionsMarket optionsMarket_,
        LendingPool lendingPool_
    ) {
        leveragePositionManager = leveragePositionManager_;
        perpetualMarket = perpetualMarket_;
        optionsMarket = optionsMarket_;
        lendingPool = lendingPool_;
    }

    /// @notice 获取某个用户的全部杠杆仓位视图。
    /// @param user 用户地址。
    /// @return views_ 该用户的杠杆仓位数组。
    function getLeveragePositions(address user) external view returns (LeveragePositionView[] memory views_) {
        uint256[] memory ids = leveragePositionManager.getUserPositions(user);
        uint256 length = ids.length;
        views_ = new LeveragePositionView[](length);

        for (uint256 i = 0; i < length; ++i) {
            views_[i] = LeveragePositionView({
                positionId: ids[i],
                position: leveragePositionManager.getPosition(ids[i])
            });
        }
    }

    /// @notice 获取某个用户的全部永续仓位视图。
    /// @param user 用户地址。
    /// @return views_ 该用户的永续仓位数组。
    function getPerpetualPositions(address user) external view returns (PerpetualPositionView[] memory views_) {
        bytes32[] memory keys = perpetualMarket.getAccountPositions(user);
        uint256 length = keys.length;
        views_ = new PerpetualPositionView[](length);

        for (uint256 i = 0; i < length; ++i) {
            views_[i] = PerpetualPositionView({
                positionKey: keys[i],
                position: perpetualMarket.getPosition(keys[i]),
                healthFactor: perpetualMarket.healthFactor(keys[i])
            });
        }
    }

    /// @notice 获取某个用户持有的全部期权编号。
    /// @param user 用户地址。
    /// @return 用户名下的 optionId 数组。
    function getOptionIds(address user) external view returns (uint256[] memory) {
        return optionsMarket.getUserOptions(user);
    }

    /// @notice 返回某个用户跨借贷/杠杆/永续/期权的聚合摘要。
    /// @param user 用户地址。
    /// @return summary 该用户的聚合信息。
    function getAccountSummary(address user) external view returns (AccountSummary memory summary) {
        summary.collateralValue = lendingPool.collateralValue(user);
        summary.borrowValue = lendingPool.borrowValue(user);
        summary.lendingHealthFactor = lendingPool.healthFactor(user);
        summary.leveragePositions = leveragePositionManager.getUserPositions(user).length;
        summary.perpetualPositions = perpetualMarket.getAccountPositions(user).length;
        summary.optionPositions = optionsMarket.getUserOptions(user).length;
    }
}
