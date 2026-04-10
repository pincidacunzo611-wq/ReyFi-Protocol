// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";

// Phase4 看永续合约。
// 这里验证开仓、资金费状态、平仓收益、keeper 清算。
contract Phase4LeverageTest is BaseSystemTest {
    function test_PerpetualMarket_OpenCloseAndFundingState() external {
        // 打开 WETH 永续市场，并把杠杆上限调大，避免测试被参数挡住。
        perpetualMarket.setMarketConfig(address(weth), 50_000, 1_000, 100, 1_000_000 * ONE, true);

        _approveAll(alice);

        // Alice 用 USDC 作为保证金做多 WETH。
        vm.prank(alice);
        bytes32 key = perpetualMarket.openPosition(address(weth), address(usdc), 10_000 * ONE, 50_000 * ONE, true, 2_100e8);

        // 开仓后，应看到持仓列表、long OI、funding 状态都发生变化。
        assertEq(perpetualMarket.getAccountPositions(alice).length, 1);
        assertEq(perpetualMarket.longOpenInterest(address(weth)), 50_000 * ONE);
        assertGt(uint256(int256(fundingRate.currentRate(address(weth)))), 0);

        // 价格上涨后平仓，Alice 应赚到更多 USDC。
        priceOracle.setPrice(address(weth), 2_400e8);
        uint256 aliceBefore = usdc.balanceOf(alice);
        vm.prank(alice);
        perpetualMarket.closePosition(key, 0, 2_300e8);
        assertGt(usdc.balanceOf(alice), aliceBefore);
    }

    function test_FuturesLiquidator_ExecutesKeeperLiquidation() external {
        // 第二个场景：keeper 帮系统执行清算。
        perpetualMarket.setMarketConfig(address(weth), 50_000, 2_000, 100, 1_000_000 * ONE, true);
        futuresLiquidator.setKeeper(keeper, true);

        _approveAll(alice);
        vm.prank(alice);
        bytes32 key = perpetualMarket.openPosition(address(weth), address(usdc), 1_000 * ONE, 5_000 * ONE, true, 2_100e8);

        // 价格暴跌后，health factor 低于 1，keeper 可以触发清算。
        priceOracle.setPrice(address(weth), 1_000e8);
        assertLt(perpetualMarket.healthFactor(key), 1e18);

        vm.prank(keeper);
        futuresLiquidator.liquidate(alice, key);
        assertFalse(perpetualMarket.getPosition(key).isOpen);
    }
}