// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IReyPair} from "../interfaces/IReyPair.sol";

contract TWAPOracle is Ownable {
    // Q112: Pair 累积价格使用的定点精度分母。
    uint256 internal constant Q112 = 2 ** 112;

    /*
        TWAP = Time Weighted Average Price，时间加权平均价。

        中文直觉：
        - 即时价格很容易被短时间大额交易冲击
        - 直接拿 spot price 去做借贷/清算风险很大
        - TWAP 通过“累计价格 / 时间”来平滑短期波动

        核心近似公式：

            averagePrice = (priceCumulativeNow - priceCumulativeLast) / timeElapsed

        这里的 cumulative 由 Pair 持续积累。
    */
    /*
        Observation 是某个 Pair 的 TWAP 观测点。
        price0CumulativeLast/price1CumulativeLast: 上次记录的 cumulative price。
        timestampLast: 上次更新 TWAP 时的 pair 时间戳。
        price0Average/price1Average: 最近一次更新后计算出来的平均价格。
    */
    struct Observation {
        uint256 price0CumulativeLast;
        uint256 price1CumulativeLast;
        uint32 timestampLast;
        uint256 price0Average;
        uint256 price1Average;
    }

    // observations: pair 地址 => 最近一次 TWAP 观测记录。
    mapping(address => Observation) public observations;

    event PairInitialized(address indexed pair, uint32 timestamp);
    event PairUpdated(address indexed pair, uint256 price0Average, uint256 price1Average, uint32 timestamp);

    error PairNotInitialized();
    error NoTimeElapsed();

    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice 为某个交易对初始化 TWAP 观察点。
    /// @dev 只在第一次接入 pair 时调用一次，之后更新走 update。
    /// @param pair 要初始化的 Pair 地址。
    function initializePair(address pair) external onlyOwner {
        (,, uint32 timestamp) = IReyPair(pair).getReserves();
        observations[pair] = Observation({
            price0CumulativeLast: IReyPair(pair).price0CumulativeLast(),
            price1CumulativeLast: IReyPair(pair).price1CumulativeLast(),
            timestampLast: timestamp,
            price0Average: 0,
            price1Average: 0
        });
        emit PairInitialized(pair, timestamp);
    }

    /// @notice 用 pair 当前 cumulative price 更新一次时间加权均价。
    /// @dev 必须保证两次 update 之间有时间经过，否则 timeElapsed=0 无法计算平均值。
    /// @param pair 要更新的 Pair 地址。
    function update(address pair) external {
        Observation storage observation = observations[pair];
        if (observation.timestampLast == 0) revert PairNotInitialized();

        uint256 price0Cumulative = IReyPair(pair).price0CumulativeLast();
        uint256 price1Cumulative = IReyPair(pair).price1CumulativeLast();
        (,, uint32 blockTimestamp) = IReyPair(pair).getReserves();
        uint32 timeElapsed = blockTimestamp - observation.timestampLast;
        if (timeElapsed == 0) revert NoTimeElapsed();

        observation.price0Average = (price0Cumulative - observation.price0CumulativeLast) / timeElapsed;
        observation.price1Average = (price1Cumulative - observation.price1CumulativeLast) / timeElapsed;
        observation.price0CumulativeLast = price0Cumulative;
        observation.price1CumulativeLast = price1Cumulative;
        observation.timestampLast = blockTimestamp;

        emit PairUpdated(pair, observation.price0Average, observation.price1Average, blockTimestamp);
    }

    /// @notice 查询在当前 TWAP 下，给定 amountIn 能换出多少 tokenOut。
    /// @dev 如果 tokenIn 是 token0，就用 price0Average；否则用 price1Average。
    /// @param pair 要查询的 Pair 地址。
    /// @param tokenIn 输入资产地址。
    /// @param amountIn 输入资产数量。
    /// @return amountOut 按 TWAP 推导出的输出数量。
    function consult(address pair, address tokenIn, uint256 amountIn) external view returns (uint256 amountOut) {
        Observation storage observation = observations[pair];
        if (observation.timestampLast == 0) revert PairNotInitialized();

        address token0 = IReyPair(pair).token0();
        if (tokenIn == token0) {
            return amountIn * observation.price0Average / Q112;
        }
        return amountIn * observation.price1Average / Q112;
    }
}
