// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";
import {RTKToken} from "../src/core/RTKToken.sol";
import {veRTK} from "../src/core/veRTK.sol";
import {LPStaking} from "../src/dex/LPStaking.sol";
import {ReyPair} from "../src/dex/ReyPair.sol";

// Phase1 覆盖最基础的一层协议能力：
// RTK 发行、ve 锁仓、Vault、手续费分发、DEX、TWAP 和 LP 奖励。
contract Phase1Test is BaseSystemTest {
    function test_RTK_EmissionCurveAndMinterGuard() external {
        vm.prank(alice);
        vm.expectRevert(RTKToken.NotMinter.selector);
        rtk.mint(alice, ONE);

        assertEq(rtk.epochEmission(), rtk.YEAR_1_EMISSION());

        vm.warp(block.timestamp + 110 weeks);
        assertEq(rtk.epochEmission(), rtk.YEAR_3_EMISSION());
    }

    function test_veRTK_LockIncreaseExtendAndWithdraw() external {
        _approveAll(alice);

        vm.startPrank(alice);
        uint256 tokenId = ve.lock(1_000 * ONE, 365 days);
        uint256 initialVotingPower = ve.votingPower(tokenId);

        ve.increase(tokenId, 500 * ONE);
        assertGt(ve.votingPower(tokenId), initialVotingPower);

        ve.extend(tokenId, 2 * 365 days);
        assertGt(ve.votingPower(tokenId), initialVotingPower);

        vm.expectRevert(veRTK.LockNotExpired.selector);
        ve.withdraw(tokenId);
        vm.stopPrank();

        vm.warp(block.timestamp + 2 * 365 days + 1);
        uint256 balanceBefore = rtk.balanceOf(alice);
        vm.prank(alice);
        ve.withdraw(tokenId);
        assertEq(rtk.balanceOf(alice), balanceBefore + 1_500 * ONE);
    }

    function test_CoreVault_DepositWithdrawAllocateAndReturn() external {
        address module = bob;
        coreVault.setModule(module, address(usdc), true);

        vm.prank(module);
        usdc.approve(address(coreVault), type(uint256).max);

        _approveAll(alice);

        vm.prank(alice);
        uint256 shares = coreVault.deposit(address(usdc), 1_000 * ONE);
        assertEq(shares, 1_000 * ONE);
        assertEq(coreVault.shareBalance(address(usdc), alice), shares);

        coreVault.allocateToModule(module, address(usdc), 400 * ONE);
        assertEq(usdc.balanceOf(module), 1_000_400 * ONE);

        coreVault.returnFromModule(module, address(usdc), 200 * ONE);
        assertEq(usdc.balanceOf(module), 1_000_200 * ONE);

        vm.prank(alice);
        uint256 withdrawn = coreVault.withdraw(address(usdc), 500 * ONE);
        assertEq(withdrawn, 500 * ONE);
    }

    function test_FeeDistributor_SplitsFeesAcrossFourBuckets() external {
        _approveAll(alice);
        vm.prank(alice);
        feeDistributor.notifyFeeReceived(address(usdc), 1_000 * ONE);

        assertEq(feeDistributor.vaultAccrued(address(usdc)), 500 * ONE);
        assertEq(feeDistributor.veAccrued(address(usdc)), 300 * ONE);
        assertEq(feeDistributor.treasuryAccrued(address(usdc)), 100 * ONE);
        assertEq(feeDistributor.buybackAccrued(address(usdc)), 100 * ONE);

        feeDistributor.distribute(address(usdc));
        assertEq(usdc.balanceOf(vaultSink), 500 * ONE);
        assertEq(usdc.balanceOf(veSink), 300 * ONE);
        assertEq(usdc.balanceOf(treasurySink), 100 * ONE);
        assertEq(usdc.balanceOf(buybackSink), 100 * ONE);
    }

    function test_DEX_TWAP_AndLPStakingFlow() external {
        ReyPair pair = _seedDexPair(address(usdc), address(weth), 200_000 * ONE, 100 * ONE, address(this));
        twapOracle.initializePair(address(pair));

        _approveAll(alice);
        vm.prank(alice);
        router.addLiquidity(address(usdc), address(weth), 20_000 * ONE, 10 * ONE, 0, 0, alice, block.timestamp);

        _approveAll(bob);
        address[] memory path = new address[](2);
        path[0] = address(usdc);
        path[1] = address(weth);
        vm.prank(bob);
        router.swapExactTokensForTokens(5_000 * ONE, 0, path, bob, block.timestamp);

        vm.warp(block.timestamp + 1 hours);
        pair.sync();
        twapOracle.update(address(pair));
        assertGt(twapOracle.consult(address(pair), address(usdc), 1_000 * ONE), 0);

        LPStaking staking = new LPStaking(address(this), address(pair), address(rtk));
        _approveAll(address(this));
        rtk.approve(address(staking), type(uint256).max);
        staking.notifyRewardAmount(0, 7_000 * ONE, 7 days);

        vm.startPrank(alice);
        pair.approve(address(staking), type(uint256).max);
        staking.stake(0, pair.balanceOf(alice));
        vm.warp(block.timestamp + 3 days);
        uint256 earnedBeforeClaim = staking.earned(0, alice);
        assertGt(earnedBeforeClaim, 0);
        staking.getReward(0);
        vm.stopPrank();

        assertEq(rtk.balanceOf(alice), 1_000_000 * ONE + earnedBeforeClaim);
    }
}