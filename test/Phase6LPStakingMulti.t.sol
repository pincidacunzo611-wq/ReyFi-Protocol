// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";
import {LPStaking} from "../src/dex/LPStaking.sol";
import {ReyPair} from "../src/dex/ReyPair.sol";

// 这组测试验证多池 LPStaking 的核心行为：
// 1. pool 0 也必须通过显式 poolId 调用。
// 2. 新增池子后，能按 poolId 独立配置奖励和质押。
// 3. 不同池子的余额与奖励严格隔离。
contract Phase6LPStakingMultiTest is BaseSystemTest {
    function test_PoolZeroWorksViaExplicitPoolId() external {
        ReyPair pair0 = _seedDexPair(address(usdc), address(weth), 200_000 * ONE, 100 * ONE, address(this));
        LPStaking staking = new LPStaking(address(this), address(pair0), address(rtk));

        pair0.transfer(alice, pair0.balanceOf(address(this)));

        _approveAll(address(this));
        rtk.approve(address(staking), type(uint256).max);
        staking.notifyRewardAmount(0, 7_000 * ONE, 7 days);

        _approveAll(alice);
        vm.startPrank(alice);
        pair0.approve(address(staking), type(uint256).max);
        staking.stake(0, pair0.balanceOf(alice));
        vm.warp(block.timestamp + 3 days);
        uint256 earnedBeforeClaim = staking.earned(0, alice);
        staking.getReward(0);
        vm.stopPrank();

        assertGt(earnedBeforeClaim, 0);
        assertEq(rtk.balanceOf(alice), 1_000_000 * ONE + earnedBeforeClaim);
    }

    function test_CanAddSecondPoolAndStakeByPoolId() external {
        ReyPair pair0 = _seedDexPair(address(usdc), address(weth), 200_000 * ONE, 100 * ONE, address(this));
        ReyPair pair1 = _seedDexPair(address(usdc), address(btc), 200_000 * ONE, 10 * ONE, address(this));

        LPStaking staking = new LPStaking(address(this), address(pair0), address(rtk));
        pair1.transfer(bob, pair1.balanceOf(address(this)));

        uint256 pool1 = staking.addPool(address(pair1));
        assertEq(pool1, 1);
        assertEq(staking.poolCount(), 2);
        assertEq(staking.poolIdByToken(address(pair1)), 1);

        _approveAll(address(this));
        rtk.approve(address(staking), type(uint256).max);
        staking.notifyRewardAmount(pool1, 14_000 * ONE, 14 days);

        _approveAll(bob);
        vm.startPrank(bob);
        pair1.approve(address(staking), type(uint256).max);
        staking.stake(pool1, pair1.balanceOf(bob));
        vm.warp(block.timestamp + 7 days);
        uint256 earnedPool1 = staking.earned(pool1, bob);
        staking.getReward(pool1);
        vm.stopPrank();

        assertGt(earnedPool1, 0);
        assertEq(rtk.balanceOf(bob), 1_000_000 * ONE + earnedPool1);
    }

    function test_MultiplePoolsKeepBalancesAndRewardsIsolated() external {
        ReyPair pair0 = _seedDexPair(address(usdc), address(weth), 200_000 * ONE, 100 * ONE, address(this));
        ReyPair pair1 = _seedDexPair(address(usdc), address(btc), 200_000 * ONE, 10 * ONE, address(this));

        LPStaking staking = new LPStaking(address(this), address(pair0), address(rtk));
        uint256 pool1 = staking.addPool(address(pair1));

        pair0.transfer(alice, pair0.balanceOf(address(this)));
        pair1.transfer(bob, pair1.balanceOf(address(this)));

        _approveAll(address(this));
        rtk.approve(address(staking), type(uint256).max);
        staking.notifyRewardAmount(0, 7_000 * ONE, 7 days);
        staking.notifyRewardAmount(pool1, 14_000 * ONE, 14 days);

        _approveAll(alice);
        vm.startPrank(alice);
        pair0.approve(address(staking), type(uint256).max);
        staking.stake(0, pair0.balanceOf(alice));
        vm.stopPrank();

        _approveAll(bob);
        vm.startPrank(bob);
        pair1.approve(address(staking), type(uint256).max);
        staking.stake(pool1, pair1.balanceOf(bob));
        vm.stopPrank();

        vm.warp(block.timestamp + 4 days);

        uint256 alicePool0Reward = staking.earned(0, alice);
        uint256 alicePool1Reward = staking.earned(pool1, alice);
        uint256 bobPool0Reward = staking.earned(0, bob);
        uint256 bobPool1Reward = staking.earned(pool1, bob);

        assertGt(alicePool0Reward, 0);
        assertEq(alicePool1Reward, 0);
        assertEq(bobPool0Reward, 0);
        assertGt(bobPool1Reward, 0);

        assertGt(staking.balanceOf(0, alice), 0);
        assertEq(staking.balanceOf(pool1, alice), 0);
        assertEq(staking.balanceOf(0, bob), 0);
        assertGt(staking.balanceOf(pool1, bob), 0);
    }
}