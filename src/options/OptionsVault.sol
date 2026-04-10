// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {ICoreVault} from "../interfaces/ICoreVault.sol";

contract OptionsVault is Ownable {
    using SafeTransfer for address;

    /*
        OptionsVault 是期权卖方流动性池。

        它和 FuturesVault 类似，都是衍生品对手方资金池，
        但它的风险画像不同：

        - 永续是线性盈亏
        - 期权是非线性赔付

        因此这里的核心不是“仓位标记”，而是：
        - premium 收进来
        - 潜在赔付资金锁住
        - 行权时赔出去
    */
    // coreVault: 预留给未来总金库联动的入口。
    ICoreVault public immutable coreVault;
    // authorizedMarkets: 哪些期权市场可以操作 Vault。
    mapping(address => bool) public authorizedMarkets;
    // availableLiquidity: 某资产当前可用于收 premium、承接赔付的可用流动性。
    mapping(address => uint256) public availableLiquidity;
    // lockedLiquidity: 某资产当前已经为未到期期权预留的赔付准备金。
    mapping(address => uint256) public lockedLiquidity;

    event MarketAuthorizationUpdated(address indexed market, bool authorized);
    event LiquidityDeposited(address indexed asset, uint256 amount);
    event LiquidityWithdrawn(address indexed asset, uint256 amount);
    event LiquidityLocked(address indexed asset, uint256 amount);
    event LiquidityUnlocked(address indexed asset, uint256 amount);
    event PremiumCaptured(address indexed asset, uint256 amount);
    event OptionPayout(address indexed asset, address indexed to, uint256 amount);

    error Unauthorized();
    error InsufficientLiquidity();

    constructor(address initialOwner, ICoreVault coreVault_) Ownable(initialOwner) {
        coreVault = coreVault_;
    }

    /// @notice 限制只有被授权的市场可以动用期权流动性池。
    modifier onlyAuthorized() {
        if (!authorizedMarkets[msg.sender]) revert Unauthorized();
        _;
    }

    /// @notice 配置某个期权市场是否有权操作 Vault。
    /// @param market 市场地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setAuthorizedMarket(address market, bool authorized) external onlyOwner {
        authorizedMarkets[market] = authorized;
        emit MarketAuthorizationUpdated(market, authorized);
    }

    /// @notice 向期权卖方池注入流动性。
    /// @param asset 注入资产。
    /// @param amount 注入数量。
    function depositLiquidity(address asset, uint256 amount) external onlyOwner {
        asset.safeTransferFrom(msg.sender, address(this), amount);
        availableLiquidity[asset] += amount;
        emit LiquidityDeposited(asset, amount);
    }

    /// @notice 从可用流动性中提取资产。
    /// @param asset 资产地址。
    /// @param amount 提取数量。
    /// @param to 接收地址。
    function withdrawLiquidity(address asset, uint256 amount, address to) external onlyOwner {
        if (availableLiquidity[asset] < amount) revert InsufficientLiquidity();
        availableLiquidity[asset] -= amount;
        asset.safeTransfer(to, amount);
        emit LiquidityWithdrawn(asset, amount);
    }

    /// @notice 为未到期期权锁定潜在赔付流动性。
    /// @param asset 资产地址。
    /// @param amount 锁定数量。
    function lockLiquidity(address asset, uint256 amount) external onlyAuthorized {
        if (availableLiquidity[asset] < amount) revert InsufficientLiquidity();
        availableLiquidity[asset] -= amount;
        lockedLiquidity[asset] += amount;
        emit LiquidityLocked(asset, amount);
    }

    /// @notice 在期权过期或行权完成后释放锁定流动性。
    /// @param asset 资产地址。
    /// @param amount 释放数量。
    function unlockLiquidity(address asset, uint256 amount) external onlyAuthorized {
        if (lockedLiquidity[asset] < amount) revert InsufficientLiquidity();
        lockedLiquidity[asset] -= amount;
        availableLiquidity[asset] += amount;
        emit LiquidityUnlocked(asset, amount);
    }

    /// @notice 把买方支付的净权利金并入卖方池。
    /// @param asset 权利金币种。
    /// @param amount 权利金数量。
    function capturePremium(address asset, uint256 amount) external onlyAuthorized {
        asset.safeTransferFrom(msg.sender, address(this), amount);
        availableLiquidity[asset] += amount;
        emit PremiumCaptured(asset, amount);
    }

    /// @notice 向行权成功的买方赔付。
    /// @param asset 赔付资产。
    /// @param to 接收赔付的地址。
    /// @param amount 赔付数量。
    function payOut(address asset, address to, uint256 amount) external onlyAuthorized {
        if (availableLiquidity[asset] < amount) revert InsufficientLiquidity();
        availableLiquidity[asset] -= amount;
        asset.safeTransfer(to, amount);
        emit OptionPayout(asset, to, amount);
    }
}
