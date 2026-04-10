// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

library Math {
    /// @notice 返回两个数中较小的那个。
    /// @param x 第一个数。
    /// @param y 第二个数。
    /// @return x 和 y 里的较小值。
    function min(uint256 x, uint256 y) internal pure returns (uint256) {
        return x < y ? x : y;
    }

    /// @notice 计算一个无符号整数的平方根，向下取整。
    /// @dev 这里使用的是 Babylonian method（巴比伦迭代法）。
    /// @param y 要开平方的数。
    /// @return z sqrt(y) 的整数部分。
    function sqrt(uint256 y) internal pure returns (uint256 z) {
        if (y == 0) return 0;
        if (y <= 3) return 1;

        z = y;
        uint256 x = y / 2 + 1;
        while (x < z) {
            z = x;
            x = (y / x + x) / 2;
        }
    }
}
