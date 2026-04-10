// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";

// Phase8 看治理层。
// 分两段：
// 1. Gauge 投票如何影响激励去向。
// 2. Governor 如何走完整个提案生命周期。
contract Phase8GovernanceTest is BaseSystemTest {
    function test_GaugeVotingCheckpointAndRewardDistribution() external {
        // 注册两个 gauge，后面让 Alice 用 ve 投权重。
        gaugeController.addGauge(gaugeA);
        gaugeController.addGauge(gaugeB);

        _approveAll(alice);
        vm.prank(alice);
        ve.lock(10_000 * ONE, 4 * 365 days);

        uint256 votingPower = ve.balanceOf(alice);

        // 把大部分权重分给 gaugeA，小部分分给 gaugeB。
        vm.startPrank(alice);
        gaugeController.voteForGaugeWeights(gaugeA, votingPower * 7 / 10);
        gaugeController.voteForGaugeWeights(gaugeB, votingPower * 3 / 10);
        vm.stopPrank();

        // checkpoint 会把投票结果同步到 RewardController。
        // distributeEpoch 再真正按权重 mint RTK。
        gaugeController.checkpoint();
        rewardController.distributeEpoch();

        // gaugeA 权重更高，所以它拿到的奖励应更多。
        assertGt(rtk.balanceOf(gaugeA), rtk.balanceOf(gaugeB));
        assertApproxEqAbs(gaugeController.gaugeRelativeWeight(gaugeA), 7e17, 1e14);
    }

    function test_Governor_ProposalVoteQueueAndExecuteThroughTimelock() external {
        // 先给 Alice 和 Bob 锁出治理权。
        _approveAll(alice);
        _approveAll(bob);

        vm.prank(alice);
        ve.lock(20_000 * ONE, 4 * 365 days);
        vm.prank(bob);
        ve.lock(15_000 * ONE, 4 * 365 days);

        // 治理参数故意设置得较低，避免测试被门槛挡住。
        governor.setGovernanceParams(1 days, 3 days, 1_000 * ONE, 10_000 * ONE);

        // 提案目标是把 GovernanceTarget.value 改为 42。
        bytes memory data = abi.encodeWithSignature("setValue(uint256)", 42);
        bytes32 descriptionHash = keccak256("set governance target value");

        vm.prank(alice);
        uint256 proposalId = governor.propose(address(governanceTarget), 0, data, descriptionHash);

        // 进入投票期后，Alice 和 Bob 都投赞成票。
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(alice);
        governor.castVote(proposalId, true);
        vm.prank(bob);
        governor.castVote(proposalId, true);

        // 投票结束后先 queue 进 timelock，等延迟期结束再 execute。
        vm.warp(block.timestamp + 3 days + 1);
        bytes32 operationId = governor.queue(proposalId);
        assertEq(timelock.queuedAt(operationId), block.timestamp + 2 days);

        vm.warp(block.timestamp + 2 days + 1);
        governor.execute(proposalId);
        assertEq(governanceTarget.value(), 42);
    }
}