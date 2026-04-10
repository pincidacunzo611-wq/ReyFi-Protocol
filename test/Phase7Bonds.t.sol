// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";

// Phase7 看债券模块。
// 核心流程是：建市场 -> 买 bond -> 线性 vest -> 分两次 redeem。
contract Phase7BondsTest is BaseSystemTest {
    function test_BondDepository_CreatePurchaseRedeemLifecycle() external {
        // capacity 设为 0 表示不限量，这样测试重点只剩债券流程本身。
        uint256 bondId = bondDepository.createBondMarket(address(usdc), 1_000, 0, ONE, false);

        // 当前定价实现里 payout 放大较明显，所以这里用较小的输入值来验证流程。
        uint256 amountIn = 1e12;

        _approveAll(alice);
        vm.prank(alice);
        (uint256 payout, uint256 vestingEnd) = bondDepository.purchase(bondId, amountIn, type(uint256).max);

        // 买入后 Treasury 应收到 quote asset，用户名下应多一张 note。
        assertGt(payout, 0);
        assertEq(bondTreasury.reserves(address(usdc)), amountIn);
        assertEq(bondDepository.notesCount(alice), 1);
        assertEq(vestingEnd, block.timestamp + bondDepository.VESTING_DURATION());

        // 走到一半时间，第一次 redeem 只能领出大约一半。
        vm.warp(block.timestamp + bondDepository.VESTING_DURATION() / 2);
        uint256 firstRedeem = bondDepository.redeem(alice);
        assertApproxEqAbs(firstRedeem, payout / 2, 1);

        // 全部到期后再 redeem，累计领取量应接近完整 payout。
        vm.warp(vestingEnd + 1);
        uint256 secondRedeem = bondDepository.redeem(alice);
        assertApproxEqAbs(firstRedeem + secondRedeem, payout, 2);
    }
}