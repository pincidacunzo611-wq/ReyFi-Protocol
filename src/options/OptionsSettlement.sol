// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";

contract OptionsSettlement is Ownable {
    /*
        OptionsSettlement 把“期权到期值”从主市场里拆出来单独计算。

        中文理解：
        - OptionsMarket 负责交易流程
        - OptionsSettlement 负责到期收益计算

        这样拆分的好处：
        - 数学逻辑更聚焦
        - 更方便未来替换结算模型
        - 主市场代码更清晰
    */
    // oracle: 期权结算价格来源。
    IPriceOracle public immutable oracle;
    // authorizedMarkets: 哪些市场地址被允许调用结算引擎。
    mapping(address => bool) public authorizedMarkets;

    event MarketAuthorizationUpdated(address indexed market, bool authorized);

    error Unauthorized();

    constructor(address initialOwner, IPriceOracle oracle_) Ownable(initialOwner) {
        oracle = oracle_;
    }

    /// @notice 只允许授权市场调用。
    modifier onlyAuthorized() {
        if (!authorizedMarkets[msg.sender]) revert Unauthorized();
        _;
    }

    /// @notice 配置某个期权市场是否有权调用结算引擎。
    /// @param market 市场地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setAuthorizedMarket(address market, bool authorized) external onlyOwner {
        authorizedMarkets[market] = authorized;
        emit MarketAuthorizationUpdated(market, authorized);
    }

    /// @notice 计算一张欧式期权在当前价格下的结算价值。
    /// @param underlying 标的资产。
    /// @param strikePrice 行权价。
    /// @param isCall 看涨还是看跌。
    /// @param amount 名义规模。
    /// @return value 该期权当前价值。
    /// @return spotPrice 当前标的现价。
    function settlementValue(
        address underlying,
        uint256 strikePrice,
        bool isCall,
        uint256 amount
    ) external view returns (uint256 value, uint256 spotPrice) {
        /*
            欧式期权到期收益：

            Call:
                max(spot - strike, 0) * amount

            Put:
                max(strike - spot, 0) * amount

            中文解释：
            - 看涨期权只在现价高于执行价时有价值
            - 看跌期权只在现价低于执行价时有价值
            - 若不价内，则收益为 0
        */
        (spotPrice,) = oracle.getPrice(underlying);

        if (isCall) {
            if (spotPrice <= strikePrice) return (0, spotPrice);
            return ((spotPrice - strikePrice) * amount / 1e8, spotPrice);
        }

        if (spotPrice >= strikePrice) return (0, spotPrice);
        return ((strikePrice - spotPrice) * amount / 1e8, spotPrice);
    }
}
