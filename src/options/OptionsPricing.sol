// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IOptionsPricing} from "../interfaces/IOptionsPricing.sol";

contract OptionsPricing is Ownable, IOptionsPricing {
    uint256 public constant PRECISION = 1e18;
    uint256 public constant YEAR = 365 days;

    /*
        当前期权定价不是完整 Black-Scholes，而是链上简化近似模型。

        这样做的目的：
        - 先把期权产品流程搭起来
        - 让时间价值和内在价值的经济逻辑先成立
        - 避免一开始引入过重的链上数学复杂度

        你可以把它理解成：

            premium = intrinsicValue + timeValue
    */
    uint256 public baseVolatilityBps;
    uint256 public timeValueMultiplierBps;

    event ParametersUpdated(uint256 baseVolatilityBps, uint256 timeValueMultiplierBps);

    constructor(address initialOwner, uint256 baseVolatilityBps_, uint256 timeValueMultiplierBps_)
        Ownable(initialOwner)
    {
        baseVolatilityBps = baseVolatilityBps_;
        timeValueMultiplierBps = timeValueMultiplierBps_;
    }

    function setParameters(uint256 baseVolatilityBps_, uint256 timeValueMultiplierBps_) external onlyOwner {
        baseVolatilityBps = baseVolatilityBps_;
        timeValueMultiplierBps = timeValueMultiplierBps_;
        emit ParametersUpdated(baseVolatilityBps_, timeValueMultiplierBps_);
    }

    function premium(
        address,
        uint256 spotPrice,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount
    ) external view returns (uint256) {
        /*
            内在价值：
            - Call: max(spot - strike, 0)
            - Put : max(strike - spot, 0)

            时间价值近似：
                baseValue * volatility * timeFactor

            中文理解：
            - 现价越有利，期权越值钱
            - 距离到期越远，期权通常越值钱
            - 波动率越高，期权通常越值钱
        */
        uint256 intrinsic;
        if (isCall) {
            intrinsic = spotPrice > strikePrice ? (spotPrice - strikePrice) * amount / 1e8 : 0;
        } else {
            intrinsic = strikePrice > spotPrice ? (strikePrice - spotPrice) * amount / 1e8 : 0;
        }

        if (block.timestamp >= expiry) {
            return intrinsic;
        }

        uint256 timeToExpiry = expiry - block.timestamp;
        uint256 timeFactor = timeToExpiry * PRECISION / YEAR;
        uint256 baseValue = spotPrice * amount / 1e8;
        uint256 timeValue =
            baseValue * baseVolatilityBps * timeValueMultiplierBps * timeFactor / 10_000 / 10_000 / PRECISION;

        return intrinsic + timeValue;
    }
}
