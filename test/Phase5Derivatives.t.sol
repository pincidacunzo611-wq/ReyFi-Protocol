// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";

// Phase5 看期权模块。
// 分别验证：定价、买入并行权、到期作废后的流动性释放。
contract Phase5DerivativesTest is BaseSystemTest {
    function test_OptionsPricing_TimeValueFallsAsExpiryApproaches() external view {
        // 同样的标的、行权价和数量下，远月期权的时间价值应高于近月。
        uint256 longDated = optionsPricing.premium(address(weth), 2_000e8, 2_100e8, block.timestamp + 30 days, true, ONE);
        uint256 shortDated = optionsPricing.premium(address(weth), 2_000e8, 2_100e8, block.timestamp + 1 days, true, ONE);
        assertGt(longDated, shortDated);
    }

    function test_OptionsMarket_BuyAndExerciseITMCall() external {
        _approveAll(alice);

        // Alice 买一张看涨期权。
        vm.prank(alice);
        uint256 optionId = optionsMarket.buyOption(address(weth), 1_800e8, block.timestamp + 7 days, true, ONE, address(usdc));

        // 买入后先确认期权仓位已经落账。
        (
            address buyer,
            ,
            ,
            ,
            ,
            ,
            uint256 premiumPaid,
            ,
            ,
            ,
            bool settled
        ) = optionsMarket.options(optionId);
        assertEq(buyer, alice);
        assertGt(premiumPaid, 0);
        assertFalse(settled);

        // 卖方资金池也应已经锁住潜在赔付流动性。
        assertGt(optionsVault.lockedLiquidity(address(usdc)), 0);

        // 当标的价格进入价内后，Alice 行权应能拿到 USDC 赔付。
        priceOracle.setPrice(address(weth), 2_300e8);
        uint256 aliceBefore = usdc.balanceOf(alice);
        vm.prank(alice);
        optionsMarket.exerciseOption(optionId);
        assertGt(usdc.balanceOf(alice), aliceBefore);

        // 行权后，该仓位应同时标记为 exercised 和 settled。
        (, , , , , , , , , bool exercisedAfter, bool settledAfter) = optionsMarket.options(optionId);
        assertTrue(exercisedAfter);
        assertTrue(settledAfter);
    }

    function test_OptionsMarket_SettleExpiredWorthlessOption() external {
        _approveAll(bob);

        // Bob 买一张深度虚值看涨，目的是走“到期作废”流程。
        vm.prank(bob);
        uint256 optionId = optionsMarket.buyOption(address(weth), 3_000e8, block.timestamp + 3 days, true, ONE, address(usdc));

        // 记录 premium 和期望的可用流动性变化。
        (, , , , , , uint256 premiumPaid, , , , ) = optionsMarket.options(optionId);
        uint256 expectedAvailable = 500_000 * ONE + premiumPaid * 9_500 / 10_000;

        // 到期后由任意人触发 settleExpired。
        vm.warp(block.timestamp + 4 days);
        vm.prank(carol);
        optionsMarket.settleExpired(optionId);

        // 虚值作废时没有赔付，但之前锁住的流动性必须释放回来。
        assertEq(optionsVault.lockedLiquidity(address(usdc)), 0);
        assertEq(optionsVault.availableLiquidity(address(usdc)), expectedAvailable);
    }
}