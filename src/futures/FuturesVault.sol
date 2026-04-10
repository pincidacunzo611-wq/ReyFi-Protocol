// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {ICoreVault} from "../interfaces/ICoreVault.sol";

contract FuturesVault is Ownable {
    using SafeTransfer for address;

    /*
        FuturesVault 是永续市场的对手方资金池。

        中文理解：
        - 交易者盈利时，钱从这里出
        - 交易者亏损时，钱回流到这里

        它把流动性分成两部分：
        - availableLiquidity：当前可用
        - lockedLiquidity：已经为仓位预留，不能随便动
    */
    // coreVault: 预留给未来和总金库联动的入口，当前教学版先独立使用。
    ICoreVault public immutable coreVault;
    // authorizedMarkets: 哪些永续市场能锁仓、赔付、捕获盈利。
    mapping(address => bool) public authorizedMarkets;
    // availableLiquidity: 某资产当前可自由赔付/可再锁定的流动性。
    mapping(address => uint256) public availableLiquidity;
    // lockedLiquidity: 某资产当前已经为仓位预留、不应再被其他仓位占用的额度。
    mapping(address => uint256) public lockedLiquidity;

    event MarketAuthorizationUpdated(address indexed market, bool authorized);
    event LiquidityDeposited(address indexed asset, uint256 amount);
    event LiquidityWithdrawn(address indexed asset, uint256 amount);
    event LiquidityLocked(address indexed asset, uint256 amount);
    event LiquidityUnlocked(address indexed asset, uint256 amount);
    event PayoutSettled(address indexed asset, address indexed to, uint256 amount);
    event ProfitCaptured(address indexed asset, uint256 amount);

    error Unauthorized();
    error InsufficientLiquidity();

    constructor(address initialOwner, ICoreVault coreVault_) Ownable(initialOwner) {
        coreVault = coreVault_;
    }

    /// @notice 只允许被授权的永续市场操作 Vault。
    modifier onlyAuthorized() {
        if (!authorizedMarkets[msg.sender]) revert Unauthorized();
        _;
    }

    /// @notice 配置某个市场是否可以操作 FuturesVault。
    /// @param market 市场地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setAuthorizedMarket(address market, bool authorized) external onlyOwner {
        authorizedMarkets[market] = authorized;
        emit MarketAuthorizationUpdated(market, authorized);
    }

    /// @notice 向永续对手方池注入流动性。
    /// @param asset 注入的资产。
    /// @param amount 注入数量。
    function depositLiquidity(address asset, uint256 amount) external onlyOwner {
        asset.safeTransferFrom(msg.sender, address(this), amount);
        availableLiquidity[asset] += amount;
        emit LiquidityDeposited(asset, amount);
    }

    /// @notice 从可用流动性里提取资产。
    /// @param asset 要提取的资产。
    /// @param amount 要提取的数量。
    /// @param to 接收提取资产的地址。
    function withdrawLiquidity(address asset, uint256 amount, address to) external onlyOwner {
        if (availableLiquidity[asset] < amount) revert InsufficientLiquidity();
        availableLiquidity[asset] -= amount;
        asset.safeTransfer(to, amount);
        emit LiquidityWithdrawn(asset, amount);
    }

    /// @notice 为某个仓位先锁定一部分对手方流动性。
    /// @param asset 锁定的资产。
    /// @param amount 锁定数量。
    function lockLiquidity(address asset, uint256 amount) external onlyAuthorized {
        if (availableLiquidity[asset] < amount) revert InsufficientLiquidity();
        availableLiquidity[asset] -= amount;
        lockedLiquidity[asset] += amount;
        emit LiquidityLocked(asset, amount);
    }

    /// @notice 在仓位减少或关闭后，释放之前锁住的流动性。
    /// @param asset 释放的资产。
    /// @param amount 释放数量。
    function unlockLiquidity(address asset, uint256 amount) external onlyAuthorized {
        uint256 locked = lockedLiquidity[asset];
        if (locked < amount) revert InsufficientLiquidity();
        lockedLiquidity[asset] = locked - amount;
        availableLiquidity[asset] += amount;
        emit LiquidityUnlocked(asset, amount);
    }

    /// @notice 向盈利交易者支付资金。
    /// @param asset 用于赔付的资产。
    /// @param to 接收赔付的地址。
    /// @param amount 赔付数量。
    function payOut(address asset, address to, uint256 amount) external onlyAuthorized {
        uint256 available = availableLiquidity[asset];
        if (available < amount) revert InsufficientLiquidity();
        availableLiquidity[asset] = available - amount;
        asset.safeTransfer(to, amount);
        emit PayoutSettled(asset, to, amount);
    }

    /// @notice 把亏损方流回来的资金记入可用流动性。
    /// @param asset 捕获盈利的资产。
    /// @param amount 捕获数量。
    function captureProfit(address asset, uint256 amount) external onlyAuthorized {
        asset.safeTransferFrom(msg.sender, address(this), amount);
        availableLiquidity[asset] += amount;
        emit ProfitCaptured(asset, amount);
    }
}
