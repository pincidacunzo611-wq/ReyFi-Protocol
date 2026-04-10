// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

library SafeTransfer {
    // 这三个错误分别对应 transfer / transferFrom / approve 调用失败。
    error TransferFailed();
    error TransferFromFailed();
    error ApproveFailed();

    /// @notice 安全地调用 ERC20.transfer。
    /// @dev 兼容两类 ERC20：
    /// 1. 正常返回 bool 的 token
    /// 2. 不返回任何数据、但调用成功即视为成功的 token
    /// @param token ERC20 代币地址。
    /// @param to 接收地址。
    /// @param amount 转账数量。
    function safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory data) =
            token.call(abi.encodeWithSelector(bytes4(keccak256("transfer(address,uint256)")), to, amount));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TransferFailed();
    }

    /// @notice 安全地调用 ERC20.transferFrom。
    /// @param token ERC20 代币地址。
    /// @param from 资金来源地址。
    /// @param to 接收地址。
    /// @param amount 转账数量。
    function safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        (bool ok, bytes memory data) = token.call(
            abi.encodeWithSelector(bytes4(keccak256("transferFrom(address,address,uint256)")), from, to, amount)
        );
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TransferFromFailed();
    }

    /// @notice 安全地调用 ERC20.approve。
    /// @param token ERC20 代币地址。
    /// @param spender 被授权地址。
    /// @param amount 授权数量。
    function safeApprove(address token, address spender, uint256 amount) internal {
        (bool ok, bytes memory data) =
            token.call(abi.encodeWithSelector(bytes4(keccak256("approve(address,uint256)")), spender, amount));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert ApproveFailed();
    }
}
