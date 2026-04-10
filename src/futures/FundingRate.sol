// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IFundingRate} from "../interfaces/IFundingRate.sol";

contract FundingRate is Ownable, IFundingRate {
    // RATE_PRECISION: 资金费率使用的统一精度，1e18 代表 100%。
    int256 public constant RATE_PRECISION = 1e18;

    /*
        FundingRate 用于解决永续合约没有到期日时的价格锚定问题。

        中文直觉：
        - 如果多头太多，说明市场偏多
        - 那就应该让多头付钱给空头
        - 反之，如果空头太多，就让空头付钱给多头

        当前实现用 open interest 的偏斜度来近似资金费率。
    */
    /*
        FundingConfig 是单个标的的资金费参数。
        supported: 该标的是否启用资金费模型。
        maxFundingRate: 单次更新允许达到的最大绝对资金费率。
        sensitivity: 偏斜度对资金费率的敏感系数。
    */
    struct FundingConfig {
        bool supported;
        int256 maxFundingRate;
        int256 sensitivity;
    }

    /*
        FundingState 是单个标的当前的持仓状态快照。
        longOpenInterest: 多头总名义持仓。
        shortOpenInterest: 空头总名义持仓。
        lastRate: 最近一次计算出来的资金费率。
    */
    struct FundingState {
        uint256 longOpenInterest;
        uint256 shortOpenInterest;
        int256 lastRate;
    }

    // configs: 标的 => 资金费参数。
    mapping(address => FundingConfig) public configs;
    // states: 标的 => 当前多空持仓和最近资金费率。
    mapping(address => FundingState) public states;
    // authorizedMarkets: 哪些永续市场可以更新 skew。
    mapping(address => bool) public authorizedMarkets;

    event MarketAuthorizationUpdated(address indexed market, bool authorized);
    event FundingConfigUpdated(address indexed indexToken, int256 maxFundingRate, int256 sensitivity);
    event FundingUpdated(address indexed indexToken, uint256 longOpenInterest, uint256 shortOpenInterest, int256 rate);

    error Unauthorized();
    error UnsupportedIndexToken();

    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice 只允许授权的永续市场更新资金费状态。
    modifier onlyAuthorized() {
        if (!authorizedMarkets[msg.sender]) revert Unauthorized();
        _;
    }

    /// @notice 配置某个市场地址是否有权更新资金费 skew。
    /// @param market 市场合约地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setAuthorizedMarket(address market, bool authorized) external onlyOwner {
        authorizedMarkets[market] = authorized;
        emit MarketAuthorizationUpdated(market, authorized);
    }

    /// @notice 设置某个标的的资金费参数。
    /// @param indexToken 标的资产地址。
    /// @param maxFundingRate 允许的最大绝对资金费率。
    /// @param sensitivity 偏斜度灵敏度，越大说明多空失衡越容易引发高资金费。
    function setFundingConfig(address indexToken, int256 maxFundingRate, int256 sensitivity) external onlyOwner {
        configs[indexToken] = FundingConfig({
            supported: true,
            maxFundingRate: maxFundingRate,
            sensitivity: sensitivity
        });
        emit FundingConfigUpdated(indexToken, maxFundingRate, sensitivity);
    }

    /// @notice 查看某个标的当前的资金费率。
    /// @param indexToken 标的资产地址。
    /// @return 当前保存的资金费率。
    function currentRate(address indexToken) external view returns (int256) {
        FundingConfig storage config = configs[indexToken];
        if (!config.supported) revert UnsupportedIndexToken();
        return states[indexToken].lastRate;
    }

    /// @notice 根据最新多空 open interest 更新资金费率。
    /// @dev 这个函数通常在永续市场开仓/平仓后被调用。
    /// @param indexToken 标的资产地址。
    /// @param longOpenInterest 最新多头总持仓。
    /// @param shortOpenInterest 最新空头总持仓。
    function updateSkew(address indexToken, uint256 longOpenInterest, uint256 shortOpenInterest) external onlyAuthorized {
        /*
            核心近似公式：

                skew = longOI - shortOI
                rate = skew * sensitivity / (longOI + shortOI + 1)

            再把结果限制在：

                [-maxFundingRate, +maxFundingRate]

            中文解释：
            - 多空越不平衡，资金费率绝对值越大
            - sensitivity 决定费率对偏斜的敏感度
            - maxFundingRate 决定上限，避免极端值
        */
        FundingConfig storage config = configs[indexToken];
        if (!config.supported) revert UnsupportedIndexToken();

        int256 skew = int256(longOpenInterest) - int256(shortOpenInterest);
        int256 denominator = int256(longOpenInterest + shortOpenInterest + 1);
        int256 rate = skew * config.sensitivity / denominator;

        if (rate > config.maxFundingRate) rate = config.maxFundingRate;
        if (rate < -config.maxFundingRate) rate = -config.maxFundingRate;

        states[indexToken] = FundingState({
            longOpenInterest: longOpenInterest,
            shortOpenInterest: shortOpenInterest,
            lastRate: rate
        });

        emit FundingUpdated(indexToken, longOpenInterest, shortOpenInterest, rate);
    }
}
