// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseSystemTest} from "./helpers/BaseSystemTest.sol";
import {DebtToken} from "../src/lending/DebtToken.sol";
import {RToken} from "../src/lending/RToken.sol";

// Phase2 只看借贷模块。
// 这里覆盖：利率曲线、存款、借款、还款、清算、ve 折扣。
contract Phase2Test is BaseSystemTest {
    function test_InterestRateModel_KinkCurveIncreasesAfterUtilizationJump() external view {
        // 利用率低时，利率应该相对温和。
        uint256 lowUtilRate = interestRateModel.borrowRate(900 * ONE, 100 * ONE);

        // 利用率高时，利率应该明显更高。
        uint256 highUtilRate = interestRateModel.borrowRate(50 * ONE, 950 * ONE);
        assertGt(highUtilRate, lowUtilRate);
    }

    function test_LendingPool_SupplyBorrowRepayFlow() external {
        // 先给系统准备 USDC 流动性，再让 Alice 用 BTC 抵押借 USDC。
        _supply(address(this), address(usdc), 300_000 * ONE);
        _supply(alice, address(btc), 10 * ONE);
        _borrow(alice, address(usdc), 100_000 * ONE);

        // 借贷市场同时会给 Alice 铸出存款凭证和债务凭证。
        (RToken btcRToken,) = _marketTokens(address(btc));
        (, DebtToken usdcDebtToken) = _marketTokens(address(usdc));

        assertEq(btcRToken.balanceOf(alice), 10 * ONE);
        assertEq(usdcDebtToken.balanceOf(alice), 100_000 * ONE);
        assertEq(lendingPool.borrowed(alice, address(usdc)), 100_000 * ONE);

        // 归还一部分 USDC 后，债务余额应同步下降。
        _approveAll(alice);
        vm.prank(alice);
        lendingPool.repay(address(usdc), 40_000 * ONE);
        assertEq(lendingPool.borrowed(alice, address(usdc)), 60_000 * ONE);
    }

    function test_LiquidationFlow_DirectAndViaEngine() external {
        // 先造出一个会被清算的仓位。
        _supply(address(this), address(usdc), 300_000 * ONE);
        _supply(alice, address(btc), 3 * ONE);
        _borrow(alice, address(usdc), 60_000 * ONE);

        // 第一次下调 BTC 价格，让健康度跌破 1。
        priceOracle.setPrice(address(btc), 15_000e8);
        assertLt(lendingPool.healthFactor(alice), 1e18);

        // 先验证直接调用 LendingPool 的清算路径。
        _approveAll(bob);
        vm.prank(bob);
        lendingPool.liquidate(alice, address(btc), address(usdc), 10_000 * ONE);
        assertLt(lendingPool.borrowed(alice, address(usdc)), 60_000 * ONE);

        // 再验证通过 LiquidationEngine 的 keeper 风格包装路径。
        priceOracle.setPrice(address(btc), 10_000e8);
        vm.prank(bob);
        liquidationEngine.execute(alice, address(btc), address(usdc), 5_000 * ONE);
        assertGt(btc.balanceOf(bob), 1_000_000 * ONE);
    }

    function test_EffectiveBorrowRate_GetsDiscountFromveBoost() external {
        // Alice 锁一笔 veRTK 后，有效借款利率应该低于基础利率。
        _approveAll(alice);
        vm.prank(alice);
        ve.lock(10_000 * ONE, 4 * 365 days);

        uint256 discounted = lendingPool.effectiveBorrowRate(alice, address(usdc));
        uint256 plain = interestRateModel.borrowRate(1_000 * ONE, 1_000 * ONE);
        assertLt(discounted, plain);
    }
}