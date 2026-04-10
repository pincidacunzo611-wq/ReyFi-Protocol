// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";
import {PositionManager} from "../src/leverage/PositionManager.sol";

// Phase3 看杠杆系统。
// 核心不是单个函数，而是保证金、借贷、仓位档案三者如何联动。
contract Phase3LendingTest is BaseSystemTest {
    // 当前 LeverageManager 自己会作为借款主体去 LendingPool 借钱。
    // 所以测试前要先给它准备一笔可抵押的 BTC。
    function _fundManagerCollateral(uint256 amount) internal {
        btc.mint(address(leverageManager), amount);
        vm.startPrank(address(leverageManager));
        btc.approve(address(lendingPool), type(uint256).max);
        lendingPool.supply(address(btc), amount);
        vm.stopPrank();
    }

    function test_LeverageManager_OpenAddMarginAndClosePosition() external {
        // 先准备系统可借流动性，再准备管理器自身的抵押能力。
        _supply(address(this), address(usdc), 400_000 * ONE);
        _fundManagerCollateral(10 * ONE);
        _approveAll(alice);

        // Alice 开仓：抵押 BTC，借 USDC，目标资产也直接记为 USDC。
        // 这样测试重点会落在仓位生命周期，而不是 swap 路径。
        vm.prank(alice);
        uint256 positionId = leverageManager.openPosition(address(btc), address(usdc), 10_000 * ONE, 3e18, 0);

        // 开仓后应同时看到保证金账本和仓位档案都更新。
        assertEq(marginAccount.balanceOf(alice, address(btc)), 10_000 * ONE);
        PositionManager.Position memory position = positionManager.getPosition(positionId);
        assertEq(position.owner, alice);
        assertEq(position.collateralAmount, 10_000 * ONE);
        assertEq(position.debtAsset, address(usdc));
        assertEq(position.targetAsset, address(usdc));
        assertTrue(position.open);

        // 再给这个仓位追加保证金。
        _approveAll(alice);
        vm.prank(alice);
        leverageManager.addMargin(positionId, 1_000 * ONE);
        assertEq(marginAccount.balanceOf(alice, address(btc)), 11_000 * ONE);
        assertEq(positionManager.getPosition(positionId).collateralAmount, 11_000 * ONE);

        // 平仓后，仓位关闭，保证金也应被拉回。
        vm.prank(alice);
        leverageManager.closePosition(positionId, 0);
        assertFalse(positionManager.getPosition(positionId).open);
        assertEq(marginAccount.balanceOf(alice, address(btc)), 0);
    }

    function test_LeverageManager_LiquidatesUnsafePosition() external {
        // 同样先准备流动性和管理器抵押能力。
        _supply(address(this), address(usdc), 400_000 * ONE);
        _fundManagerCollateral(10 * ONE);
        _approveAll(alice);

        // Alice 开一个更激进的仓位，后面用价格下跌把它打到可清算。
        vm.prank(alice);
        uint256 positionId = leverageManager.openPosition(address(btc), address(usdc), 20_000 * ONE, 4e18, 0);

        // 大幅下调 BTC 价格，让仓位健康度跌破清算阈值。
        priceOracle.setPrice(address(btc), 1e8);
        assertLt(leverageManager.positionHealthFactor(positionId), 11e17);

        // Bob 清算后，应拿到抵押品，仓位也应关闭。
        uint256 keeperBalanceBefore = btc.balanceOf(bob);
        vm.prank(bob);
        leverageManager.liquidatePosition(positionId);
        assertFalse(positionManager.getPosition(positionId).open);
        assertGt(btc.balanceOf(bob), keeperBalanceBefore);
    }
}