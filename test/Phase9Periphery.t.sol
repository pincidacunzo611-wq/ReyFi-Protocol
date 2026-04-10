// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest, MulticallHarness} from "./helpers/BaseSystemTest.sol";
import {ERC20} from "../src/token/ERC20.sol";
import {PositionViewer} from "../src/periphery/PositionViewer.sol";

// Phase9 看外围工具层。
// 核心关注点：Viewer 汇总、CrossModuleRouter 串模块、Multicall 批处理。
contract Phase9PeripheryTest is BaseSystemTest {
    // 和杠杆测试一样，先给管理器自己准备抵押能力。
    function _fundManagerCollateral(uint256 amount) internal {
        btc.mint(address(leverageManager), amount);
        vm.startPrank(address(leverageManager));
        btc.approve(address(lendingPool), type(uint256).max);
        lendingPool.supply(address(btc), amount);
        vm.stopPrank();
    }

    function test_PositionViewer_AggregatesLendingLeveragePerpAndOptionState() external {
        // 先做出四类状态：借贷、杠杆、永续、期权。
        _supply(address(this), address(usdc), 400_000 * ONE);
        _fundManagerCollateral(10 * ONE);

        _supply(alice, address(btc), 2 * ONE);
        _borrow(alice, address(usdc), 10_000 * ONE);

        vm.prank(alice);
        leverageManager.openPosition(address(btc), address(usdc), 1_000 * ONE, 2e18, 0);

        perpetualMarket.setMarketConfig(address(weth), 10_000, 1_000, 100, 1_000_000 * ONE, true);
        _approveAll(alice);
        vm.prank(alice);
        perpetualMarket.openPosition(address(weth), address(usdc), 8_000 * ONE, 8_000 * ONE, true, 2_100e8);

        _approveAll(alice);
        vm.prank(alice);
        optionsMarket.buyOption(address(weth), 1_900e8, block.timestamp + 7 days, true, ONE, address(usdc));

        // Viewer 不创造新状态，它的意义是把多个模块的数据按用户维度重新组织。
        PositionViewer.AccountSummary memory summary = positionViewer.getAccountSummary(alice);
        assertEq(summary.leveragePositions, 1);
        assertEq(summary.perpetualPositions, 1);
        assertEq(summary.optionPositions, 1);
        assertGt(summary.collateralValue, 0);
        assertGt(summary.borrowValue, 0);
    }

    function test_CrossModuleRouter_DepositAndLeverageLP_UsesRouterAsIntegratedActor() external {
        // 这个测试展示一键式产品路径：
        // 用户只调一次 Router，Router 自己去做 supply、borrow、swap、addLiquidity。
        _seedDexPair(address(usdc), address(weth), 500_000 * ONE, 250 * ONE, address(this));
        _supply(address(this), address(usdc), 400_000 * ONE);

        _approveAll(alice);
        vm.prank(alice);
        crossModuleRouter.depositAndLeverageLP(address(btc), ONE, address(usdc), 10_000 * ONE, address(usdc), address(weth));

        // 验证最终结果：Alice 拿到 LP，而 Router 自己名下持有抵押和债务。
        address pair = factory.pairFor(address(usdc), address(weth));
        assertGt(ERC20(pair).balanceOf(alice), 0);
        assertEq(lendingPool.supplied(address(crossModuleRouter), address(btc)), ONE);
        assertEq(lendingPool.borrowed(address(crossModuleRouter), address(usdc)), 10_000 * ONE);
    }

    function test_CrossModuleRouter_DepositAndAutoLock_RunsUnderRouterContext() external {
        // 这条路径用来强调当前实现细节：
        // Router 内部继续调用 Vault 和 veRTK 时，最终持仓主体是 Router 自己。
        _approveAll(alice);

        vm.prank(alice);
        crossModuleRouter.depositAndAutoLock(address(usdc), 100 * ONE, 365 days);

        assertEq(coreVault.shareBalance(address(usdc), address(crossModuleRouter)), 100 * ONE);
        assertEq(ve.userTokenIds(address(crossModuleRouter)).length, 1);
    }

    function test_Multicall_BatchesCallsInCurrentContractContext() external {
        // Multicall 用 delegatecall，所以所有子调用都在 harness 自己的上下文里执行。
        MulticallHarness harness = new MulticallHarness();

        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeWithSelector(MulticallHarness.setStored.selector, 10);
        calls[1] = abi.encodeWithSelector(MulticallHarness.addStored.selector, 5);

        harness.multicall(calls);
        assertEq(harness.stored(), 15);
    }
}