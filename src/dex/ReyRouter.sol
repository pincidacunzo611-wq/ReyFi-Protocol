// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {IReyFactory} from "../interfaces/IReyFactory.sol";
import {IReyPair} from "../interfaces/IReyPair.sol";
import {IReyRouter} from "../interfaces/IReyRouter.sol";

contract ReyRouter is IReyRouter {
    using SafeTransfer for address;

    /*
        Router 是“用户友好层”，Pair 是“底层状态机”。

        这版 Router 已经改成：
        - 优先通过 factory.pairFor(tokenA, tokenB) 直接计算 pair 地址
        - 不再把读取存储映射作为主路径

        中文理解：
        Router 现在和 CREATE2 工厂配合后，可以：
        - 先算出某 token 对理论上的 pair 地址
        - 如果该地址还没代码，再调用 createPair 创建

        这样做的好处是：
        - 地址推导更确定
        - 路由和外围模块对 pair 地址的理解一致
    */
    // BPS/FEE_BPS: 路由层和 Pair 保持一致的费率参数，用于链上报价。
    uint256 internal constant BPS = 10_000;
    uint256 internal constant FEE_BPS = 30;

    // factory: 用来计算/创建 pair 的工厂。
    IReyFactory public immutable factory;

    error Expired();
    error PairNotFound();
    error InvalidPath();
    error InsufficientAAmount();
    error InsufficientBAmount();
    error InsufficientOutputAmount();

    constructor(IReyFactory factory_) {
        factory = factory_;
    }

    /// @notice 向某个交易对添加流动性。
    /// @dev 如果 pair 还不存在，Router 会先创建它，再根据当前池子比例决定实际使用的 amountA/amountB。
    /// @param tokenA 第一个 token。
    /// @param tokenB 第二个 token。
    /// @param amountADesired 用户愿意投入的 A 数量。
    /// @param amountBDesired 用户愿意投入的 B 数量。
    /// @param amountAMin A 的最小可接受实际投入量。
    /// @param amountBMin B 的最小可接受实际投入量。
    /// @param to 接收 LP token 的地址。
    /// @param deadline 交易截止时间。
    /// @return amountA 实际投入的 A 数量。
    /// @return amountB 实际投入的 B 数量。
    /// @return liquidity 最终铸造出来的 LP 数量。
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        if (block.timestamp > deadline) revert Expired();
        address pair = factory.pairFor(tokenA, tokenB);
        if (pair.code.length == 0) {
            pair = factory.createPair(tokenA, tokenB);
        }

        (amountA, amountB) = _calculateLiquidityAmounts(
            pair, tokenA, tokenB, amountADesired, amountBDesired, amountAMin, amountBMin
        );
        tokenA.safeTransferFrom(msg.sender, pair, amountA);
        tokenB.safeTransferFrom(msg.sender, pair, amountB);
        liquidity = IReyPair(pair).mint(to);
    }

    /// @notice 从交易对移除流动性并取回两边资产。
    /// @param tokenA 第一个 token。
    /// @param tokenB 第二个 token。
    /// @param liquidity 要销毁的 LP 数量。
    /// @param amountAMin A 的最小可接受提取量。
    /// @param amountBMin B 的最小可接受提取量。
    /// @param to 接收提取资产的地址。
    /// @param deadline 交易截止时间。
    /// @return amountA 实际拿回的 A 数量。
    /// @return amountB 实际拿回的 B 数量。
    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB) {
        if (block.timestamp > deadline) revert Expired();
        address pair = factory.pairFor(tokenA, tokenB);
        if (pair == address(0) || pair.code.length == 0) revert PairNotFound();

        pair.safeTransferFrom(msg.sender, pair, liquidity);
        (uint256 amount0, uint256 amount1) = IReyPair(pair).burn(to);
        (address token0,) = _sortTokens(tokenA, tokenB);
        (amountA, amountB) = tokenA == token0 ? (amount0, amount1) : (amount1, amount0);
        if (amountA < amountAMin) revert InsufficientAAmount();
        if (amountB < amountBMin) revert InsufficientBAmount();
    }

    /// @notice 按给定路径做精确输入的多跳兑换。
    /// @dev amounts 会先整体算好，再逐跳调用 Pair.swap。
    /// @param amountIn 输入 token 数量。
    /// @param amountOutMin 最终输出的最小可接受数量。
    /// @param path 兑换路径，例如 [USDC, WETH, WBTC]。
    /// @param to 最终接收输出资产的地址。
    /// @param deadline 交易截止时间。
    /// @return amounts 路径上每一跳的输入/输出数量数组。
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts) {
        if (block.timestamp > deadline) revert Expired();
        if (path.length < 2) revert InvalidPath();

        amounts = getAmountsOut(amountIn, path);
        uint256 finalAmount = amounts[amounts.length - 1];
        if (finalAmount < amountOutMin) revert InsufficientOutputAmount();

        address firstPair = factory.pairFor(path[0], path[1]);
        if (firstPair == address(0) || firstPair.code.length == 0) revert PairNotFound();
        path[0].safeTransferFrom(msg.sender, firstPair, amounts[0]);

        for (uint256 i = 0; i < path.length - 1; ++i) {
            address input = path[i];
            address output = path[i + 1];
            address pair = factory.pairFor(input, output);
            address recipient = i < path.length - 2 ? factory.pairFor(output, path[i + 2]) : to;
            IReyPair(pair).swap(input, amounts[i], recipient);
        }
    }

    /// @notice 沿着给定路径预估每一跳的输出数量。
    /// @param amountIn 初始输入量。
    /// @param path 路径数组。
    /// @return amounts 每一跳对应的数量。
    function getAmountsOut(uint256 amountIn, address[] memory path) public view returns (uint256[] memory amounts) {
        if (path.length < 2) revert InvalidPath();
        amounts = new uint256[](path.length);
        amounts[0] = amountIn;
        for (uint256 i = 0; i < path.length - 1; ++i) {
            address pair = factory.pairFor(path[i], path[i + 1]);
            if (pair == address(0) || pair.code.length == 0) revert PairNotFound();
            (uint112 reserveIn, uint112 reserveOut,) = _orderedReserves(pair, path[i], path[i + 1]);
            amounts[i + 1] = getAmountOut(amounts[i], reserveIn, reserveOut);
        }
    }

    /// @notice 按池子当前储备比，计算最合理的配对数量。
    /// @param amountA 用户手里准备投入的 A 数量。
    /// @param reserveA 池子中 A 的储备量。
    /// @param reserveB 池子中 B 的储备量。
    /// @return amountB 为维持池子比例所需的 B 数量。
    function quote(uint256 amountA, uint256 reserveA, uint256 reserveB) public pure returns (uint256 amountB) {
        /*
            最优对价公式：

                amountB = amountA * reserveB / reserveA

            中文解释：
            - 如果池子当前比例是 reserveA : reserveB
            - 那么新加池也应该尽量按相同的比例注入
            - 否则多出的一边会因为比例不对而无法有效铸造 LP
        */
        if (amountA == 0) return 0;
        return amountA * reserveB / reserveA;
    }

    /// @notice 在给定输入储备和输出储备下，估算单跳兑换的输出量。
    /// @param amountIn 输入量。
    /// @param reserveIn 输入资产储备。
    /// @param reserveOut 输出资产储备。
    /// @return 按常数积公式和手续费推导的输出数量。
    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
        uint256 amountInWithFee = amountIn * (BPS - FEE_BPS);
        return amountInWithFee * reserveOut / (reserveIn * BPS + amountInWithFee);
    }

    /// @notice 根据池子储备和用户 desired/min 参数，算出本次加池真正使用的两边数量。
    /// @param pair 目标 Pair 地址。
    /// @param tokenA 第一个 token。
    /// @param tokenB 第二个 token。
    /// @param amountADesired 用户愿意投入的 A 数量。
    /// @param amountBDesired 用户愿意投入的 B 数量。
    /// @param amountAMin A 的最小可接受投入量。
    /// @param amountBMin B 的最小可接受投入量。
    /// @return amountA 实际采用的 A 数量。
    /// @return amountB 实际采用的 B 数量。
    function _calculateLiquidityAmounts(
        address pair,
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin
    ) internal view returns (uint256 amountA, uint256 amountB) {
        (uint112 reserveA, uint112 reserveB,) = _orderedReserves(pair, tokenA, tokenB);
        if (reserveA == 0 && reserveB == 0) {
            return (amountADesired, amountBDesired);
        }

        uint256 optimalB = quote(amountADesired, reserveA, reserveB);
        if (optimalB <= amountBDesired) {
            if (optimalB < amountBMin) revert InsufficientBAmount();
            return (amountADesired, optimalB);
        }

        uint256 optimalA = quote(amountBDesired, reserveB, reserveA);
        if (optimalA < amountAMin) revert InsufficientAAmount();
        return (optimalA, amountBDesired);
    }

    /// @notice 读取某个 pair 的储备，并按 tokenA/tokenB 的输入顺序重新排列。
    /// @param pair Pair 地址。
    /// @param tokenA 第一个 token。
    /// @param tokenB 第二个 token。
    /// @return reserveA 按 tokenA 顺序排列后的储备。
    /// @return reserveB 按 tokenB 顺序排列后的储备。
    /// @return blockTimestampLast pair 上次更新储备的时间戳。
    function _orderedReserves(address pair, address tokenA, address tokenB)
        internal
        view
        returns (uint112 reserveA, uint112 reserveB, uint32 blockTimestampLast)
    {
        (address token0,) = _sortTokens(tokenA, tokenB);
        (uint112 reserve0, uint112 reserve1, uint32 timestamp) = IReyPair(pair).getReserves();
        (reserveA, reserveB, blockTimestampLast) =
            tokenA == token0 ? (reserve0, reserve1, timestamp) : (reserve1, reserve0, timestamp);
    }

    /// @notice 对两个 token 地址做固定排序。
    /// @param tokenA 第一个 token。
    /// @param tokenB 第二个 token。
    /// @return token0 较小地址的 token。
    /// @return token1 较大地址的 token。
    function _sortTokens(address tokenA, address tokenB) internal pure returns (address token0, address token1) {
        (token0, token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
    }
}
