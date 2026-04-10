// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";
import {LPStaking} from "../src/dex/LPStaking.sol";
import {ERC20} from "../src/token/ERC20.sol";

// 这里不单看某一个模块，而是看真实用户路径如何把多个模块串起来。
contract IntegrationFlowsTest is BaseSystemTest {
    function test_UserJourney_FromDEXAndStakingToGovernanceRewards() external {
        _seedDexPair(address(usdc), address(weth), 300_000 * ONE, 150 * ONE, address(this));
        _approveAll(alice);
        vm.prank(alice);
        router.addLiquidity(address(usdc), address(weth), 20_000 * ONE, 10 * ONE, 0, 0, alice, block.timestamp);

        address pair = factory.pairFor(address(usdc), address(weth));
        LPStaking staking = new LPStaking(address(this), pair, address(rtk));
        rtk.approve(address(staking), type(uint256).max);
        staking.notifyRewardAmount(0, 14_000 * ONE, 14 days);

        vm.startPrank(alice);
        ERC20(pair).approve(address(staking), type(uint256).max);
        staking.stake(0, ERC20(pair).balanceOf(alice));
        ve.lock(5_000 * ONE, 4 * 365 days);
        vm.stopPrank();

        gaugeController.addGauge(gaugeA);
        vm.prank(alice);
        gaugeController.voteForGaugeWeights(gaugeA, 1e18);
        gaugeController.checkpoint();
        rewardController.distributeEpoch();

        vm.warp(block.timestamp + 7 days);
        vm.prank(alice);
        staking.getReward(0);

        assertGt(rtk.balanceOf(alice), 1_000_000 * ONE - 5_000 * ONE);
        assertGt(rtk.balanceOf(gaugeA), 0);
    }

    function test_UserJourney_BorrowGetsLiquidatedThenBuysBond() external {
        _supply(address(this), address(usdc), 400_000 * ONE);
        _supply(alice, address(btc), 2 * ONE);
        _borrow(alice, address(usdc), 40_000 * ONE);

        priceOracle.setPrice(address(btc), 12_000e8);
        _approveAll(bob);
        vm.prank(bob);
        lendingPool.liquidate(alice, address(btc), address(usdc), 10_000 * ONE);
        assertLt(lendingPool.healthFactor(alice), type(uint256).max);

        uint256 bondId = bondDepository.createBondMarket(address(usdc), 1_500, 0, ONE, false);
        uint256 amountIn = 1e12;
        vm.prank(bob);
        bondDepository.purchase(bondId, amountIn, type(uint256).max);

        vm.warp(block.timestamp + bondDepository.VESTING_DURATION() + 1);
        uint256 redeemed = bondDepository.redeem(bob);
        assertGt(redeemed, 0);
    }
}