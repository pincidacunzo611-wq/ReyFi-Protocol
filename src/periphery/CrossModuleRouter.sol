// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {ICoreVault} from "../interfaces/ICoreVault.sol";
import {ILendingPool} from "../interfaces/ILendingPool.sol";
import {ILeverageManager} from "../interfaces/ILeverageManager.sol";
import {IPerpetualMarket} from "../interfaces/IPerpetualMarket.sol";
import {IOptionsMarket} from "../interfaces/IOptionsMarket.sol";
import {IReyRouter} from "../interfaces/IReyRouter.sol";
import {IveRTK} from "../interfaces/IveRTK.sol";
import {IRTKToken} from "../interfaces/IRTKToken.sol";

contract CrossModuleRouter {
    using SafeTransfer for address;

    /*
        CrossModuleRouter 是“产品化入口”。

        它不发明新的金融逻辑，而是把已有模块串起来：
        - Vault
        - Lending
        - DEX
        - veToken
        - Futures
        - Options

        中文理解：
        协议层是功能模块，Router 层是用户体验模块。
    */
    // coreVault: 协议金库入口。
    ICoreVault public immutable coreVault;
    // lendingPool: 借贷入口。
    ILendingPool public immutable lendingPool;
    // leverageManager: 杠杆入口，当前主要预留给后续扩展。
    ILeverageManager public immutable leverageManager;
    // perpetualMarket: 永续合约市场入口。
    IPerpetualMarket public immutable perpetualMarket;
    // optionsMarket: 期权市场入口。
    IOptionsMarket public immutable optionsMarket;
    // reyRouter: DEX 路由入口。
    IReyRouter public immutable reyRouter;
    // veToken: 锁仓治理代币。
    IveRTK public immutable veToken;
    // rtk: 协议主代币。
    IRTKToken public immutable rtk;

    event DepositAndLeverageLPExecuted(
        address indexed user,
        address depositAsset,
        uint256 depositAmount,
        address borrowAsset,
        uint256 borrowAmount,
        address tokenA,
        address tokenB,
        uint256 liquidity
    );
    event DepositAndAutoLockExecuted(
        address indexed user,
        address asset,
        uint256 amount,
        uint256 shares,
        uint256 lockDuration,
        uint256 tokenId,
        uint256 lockAmount
    );
    event HedgedFuturesPositionExecuted(
        address indexed user,
        bytes32 indexed positionKey,
        uint256 optionId,
        address indexToken,
        uint256 size,
        bool isLong
    );

    /*
        LPRouteContext 是“一键借贷后加 LP”流程中的中间结果。
        amountTokenA: 最终准备投入池子的 tokenA 数量。
        amountTokenB: 最终准备投入池子的 tokenB 数量。
    */
    struct LPRouteContext {
        uint256 amountTokenA;
        uint256 amountTokenB;
    }

    constructor(
        ICoreVault coreVault_,
        ILendingPool lendingPool_,
        ILeverageManager leverageManager_,
        IPerpetualMarket perpetualMarket_,
        IOptionsMarket optionsMarket_,
        IReyRouter reyRouter_,
        IveRTK veToken_,
        IRTKToken rtk_
    ) {
        coreVault = coreVault_;
        lendingPool = lendingPool_;
        leverageManager = leverageManager_;
        perpetualMarket = perpetualMarket_;
        optionsMarket = optionsMarket_;
        reyRouter = reyRouter_;
        veToken = veToken_;
        rtk = rtk_;
    }

    /// @notice 一键完成“存抵押 -> 借款 -> 换币 -> 加 LP”。
    /// @param depositAsset 用户先拿来做抵押的资产。
    /// @param depositAmount 抵押数量。
    /// @param borrowAsset 想从借贷池借出的资产。
    /// @param borrowAmount 借出数量。
    /// @param tokenA 要加入 LP 的第一种资产。
    /// @param tokenB 要加入 LP 的第二种资产。
    function depositAndLeverageLP(
        address depositAsset,
        uint256 depositAmount,
        address borrowAsset,
        uint256 borrowAmount,
        address tokenA,
        address tokenB
    ) external {
        _supplyAndBorrowForLP(depositAsset, depositAmount, borrowAsset, borrowAmount);
        LPRouteContext memory ctx = _prepareLPAssets(borrowAsset, borrowAmount, tokenA, tokenB);
        tokenA.safeApprove(address(reyRouter), 0);
        tokenA.safeApprove(address(reyRouter), ctx.amountTokenA);
        tokenB.safeApprove(address(reyRouter), 0);
        tokenB.safeApprove(address(reyRouter), ctx.amountTokenB);
        (, , uint256 liquidity) = reyRouter.addLiquidity(
            tokenA,
            tokenB,
            ctx.amountTokenA,
            ctx.amountTokenB,
            0,
            0,
            msg.sender,
            block.timestamp
        );

        emit DepositAndLeverageLPExecuted(
            msg.sender,
            depositAsset,
            depositAmount,
            borrowAsset,
            borrowAmount,
            tokenA,
            tokenB,
            liquidity
        );
    }

    /// @notice 一键完成“存入 Vault + 用现有 RTK 锁成 veRTK”。
    /// @dev 当前实现里 Vault 存的是 `asset`，锁仓的是用户账户里已有的 RTK。
    /// @param asset 存入 Vault 的资产。
    /// @param amount 存入数量，同时也会按同样数量去锁 RTK。
    /// @param lockDuration 锁仓时长。
    function depositAndAutoLock(address asset, uint256 amount, uint256 lockDuration) external {
        asset.safeTransferFrom(msg.sender, address(this), amount);
        asset.safeApprove(address(coreVault), 0);
        asset.safeApprove(address(coreVault), amount);

        uint256 shares = coreVault.deposit(asset, amount);
        address(rtk).safeTransferFrom(msg.sender, address(this), amount);
        address(rtk).safeApprove(address(veToken), 0);
        address(rtk).safeApprove(address(veToken), amount);
        uint256 tokenId = veToken.lock(amount, lockDuration);

        emit DepositAndAutoLockExecuted(msg.sender, asset, amount, shares, lockDuration, tokenId, amount);
    }

    /// @notice 一键做“永续仓位 + 反向期权”对冲。
    /// @param indexToken 标的资产。
    /// @param size 永续和期权共同采用的名义规模。
    /// @param isLong 永续方向，true 多头，false 空头。
    /// @param strikePrice 期权行权价。
    /// @param optionExpiry 期权到期时间。
    /// @return positionKey 新开的永续仓位 key。
    /// @return optionId 新买入的期权编号。
    function hedgedFuturesPosition(
        address indexToken,
        uint256 size,
        bool isLong,
        uint256 strikePrice,
        uint256 optionExpiry
    ) external returns (bytes32 positionKey, uint256 optionId) {
        /*
            这是一个典型的跨模块对冲流程：

            1. 在永续市场开方向仓位
            2. 同时买一个反方向期权

            中文解释：
            - 如果期货仓位判断对了，期货盈利
            - 如果走势不利，期权能提供部分保护

            它展示了为什么“期货”和“期权”放在一个协议里会有组合价值。
        */
        positionKey = perpetualMarket.openPosition(indexToken, indexToken, size / 5, size, isLong, type(uint256).max);
        optionId = optionsMarket.buyOption(indexToken, strikePrice, optionExpiry, !isLong, size, indexToken);

        emit HedgedFuturesPositionExecuted(msg.sender, positionKey, optionId, indexToken, size, isLong);
    }

    /// @notice 先把用户资产存入借贷池，再从借贷池借款。
    /// @param depositAsset 作为抵押存进去的资产。
    /// @param depositAmount 存入数量。
    /// @param borrowAsset 要借出的资产。
    /// @param borrowAmount 要借出的数量。
    function _supplyAndBorrowForLP(
        address depositAsset,
        uint256 depositAmount,
        address borrowAsset,
        uint256 borrowAmount
    ) internal {
        depositAsset.safeTransferFrom(msg.sender, address(this), depositAmount);
        depositAsset.safeApprove(address(lendingPool), 0);
        depositAsset.safeApprove(address(lendingPool), depositAmount);
        lendingPool.supply(depositAsset, depositAmount);
        lendingPool.borrow(borrowAsset, borrowAmount);
    }

    /// @notice 把借来的某种资产整理成适合加入 tokenA/tokenB 池子的两边数量。
    /// @param borrowAsset 借出来的原始资产。
    /// @param borrowAmount 借出来的数量。
    /// @param tokenA LP 第一边资产。
    /// @param tokenB LP 第二边资产。
    /// @return ctx 处理后的两边资产数量。
    function _prepareLPAssets(address borrowAsset, uint256 borrowAmount, address tokenA, address tokenB)
        internal
        returns (LPRouteContext memory ctx)
    {
        ctx.amountTokenA = borrowAsset == tokenA ? borrowAmount / 2 : 0;
        ctx.amountTokenB = borrowAsset == tokenB ? borrowAmount / 2 : 0;

        if (borrowAsset == tokenA && borrowAsset != tokenB) {
            ctx.amountTokenB = borrowAmount - ctx.amountTokenA;
            ctx.amountTokenB = _swapSingleHop(borrowAsset, tokenB, ctx.amountTokenB);
            return ctx;
        }

        if (borrowAsset == tokenB && borrowAsset != tokenA) {
            ctx.amountTokenA = borrowAmount - ctx.amountTokenB;
            ctx.amountTokenA = _swapSingleHop(borrowAsset, tokenA, ctx.amountTokenA);
            return ctx;
        }

        if (borrowAsset != tokenA && borrowAsset != tokenB) {
            uint256 half = borrowAmount / 2;
            ctx.amountTokenA = _swapSingleHop(borrowAsset, tokenA, half);
            ctx.amountTokenB = _swapSingleHop(borrowAsset, tokenB, borrowAmount - half);
        }
    }

    /// @notice 做一次单跳兑换，把一种资产换成另一种。
    /// @param tokenIn 输入资产。
    /// @param tokenOut 输出资产。
    /// @param amountIn 输入数量。
    /// @return amountOut 最终拿到的输出数量。
    function _swapSingleHop(address tokenIn, address tokenOut, uint256 amountIn) internal returns (uint256 amountOut) {
        tokenIn.safeApprove(address(reyRouter), 0);
        tokenIn.safeApprove(address(reyRouter), amountIn);

        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;

        uint256[] memory amounts = reyRouter.swapExactTokensForTokens(amountIn, 0, path, address(this), block.timestamp);
        return amounts[amounts.length - 1];
    }
}
