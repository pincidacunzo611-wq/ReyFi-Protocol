// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Multicall {
    /*
        Multicall 允许把多次内部调用打包成一次外部交易。

        当前实现使用 delegatecall。

        中文理解：
        - 被打包的每个调用都在“当前合约上下文”里执行
        - 所以修改的是当前合约的状态，而不是目标外部合约的状态

        这类实现适合：
        - 当前合约本身提供多种方法，用户想一次性串起来

        不适合：
        - 把它误当成任意外部合约的万能批量调用器
    */
    /// @notice 把多次对当前合约的内部调用打包成一次外部交易。
    /// @dev 使用 delegatecall，所以每个子调用都在当前合约上下文中执行。
    /// @param data 要批量执行的 calldata 数组。
    /// @return results 每个子调用返回的数据。
    function multicall(bytes[] calldata data) external payable returns (bytes[] memory results) {
        uint256 length = data.length;
        results = new bytes[](length);

        for (uint256 i = 0; i < length; ++i) {
            (bool success, bytes memory result) = address(this).delegatecall(data[i]);
            require(success, "MULTICALL_FAILED");
            results[i] = result;
        }
    }
}
