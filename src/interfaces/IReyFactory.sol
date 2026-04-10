// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IReyFactory {
    /// @notice 兼容接口保留，当前实现内部等价于 `pairFor(tokenA, tokenB)`
    function getPair(address tokenA, address tokenB) external view returns (address pair);

    /// @notice 基于排序后的 token 对，用 CREATE2 规则推导 pair 地址
    function pairFor(address tokenA, address tokenB) external view returns (address pair);

    /// @notice 如果 pair 还未部署，则用 CREATE2 创建；如果已存在则应当回退
    function createPair(address tokenA, address tokenB) external returns (address pair);
}
