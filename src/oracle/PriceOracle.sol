// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";

contract PriceOracle is Ownable, IPriceOracle {
    /*
        PriceOracle 当前是最简单的 owner 喂价模型。

        它的教学意义很强：
        - 先把整个系统的价格依赖跑通
        - 先验证借贷、清算、衍生品公式是否成立
        - 再考虑升级成 Chainlink / TWAP / 多源聚合

        这里的重点不是喂价方式高级，而是让“价格是全系统风险基础设施”这件事先成立。
    */
    /*
        PriceData 是某个资产当前价格快照。
        price: 当前价格，默认按 1e8 精度表示，比如 30000e8。
        updatedAt: 价格最后一次写入的时间戳。
        supported: 该资产是否被系统接受。
    */
    struct PriceData {
        uint256 price;
        uint256 updatedAt;
        bool supported;
    }

    // prices: 资产地址 => 当前价格记录。
    mapping(address => PriceData) public prices;

    event PriceUpdated(address indexed asset, uint256 price, uint256 updatedAt);
    event AssetConfigured(address indexed asset, bool supported);

    error UnsupportedAsset();

    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice 把某个资产加入或移出可支持价格列表。
    /// @dev 当前是 owner 手动配置模型，所以必须先 supported，后续才能 setPrice/getPrice。
    /// @param asset 要配置的资产地址。
    /// @param supported true 表示启用该资产，false 表示停用。
    function setSupportedAsset(address asset, bool supported) external onlyOwner {
        prices[asset].supported = supported;
        emit AssetConfigured(asset, supported);
    }

    /// @notice 手动设置某个资产的价格。
    /// @dev 这是教学版最简单的价格源，真实生产环境通常会换成 Chainlink、TWAP 或多源聚合。
    /// @param asset 要设置价格的资产地址。
    /// @param price 资产价格，默认按 1e8 精度表示。
    function setPrice(address asset, uint256 price) external onlyOwner {
        if (!prices[asset].supported) revert UnsupportedAsset();
        prices[asset].price = price;
        prices[asset].updatedAt = block.timestamp;
        emit PriceUpdated(asset, price, block.timestamp);
    }

    /// @notice 读取某个资产的当前价格和更新时间。
    /// @param asset 要查询的资产地址。
    /// @return price 当前价格，默认 1e8 精度。
    /// @return updatedAt 最后一次写入价格的时间戳。
    function getPrice(address asset) external view returns (uint256 price, uint256 updatedAt) {
        PriceData storage data = prices[asset];
        if (!data.supported) revert UnsupportedAsset();
        return (data.price, data.updatedAt);
    }
}
