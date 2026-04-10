// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {ICoreVault} from "../interfaces/ICoreVault.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {MultiAssetAccounting} from "../libraries/MultiAssetAccounting.sol";

contract CoreVault is Ownable, ICoreVault {
    using SafeTransfer for address;
    using MultiAssetAccounting for MultiAssetAccounting.AssetState;

    /*
        CoreVault 是协议级资金中枢。

        设计目标：
        - 用户把资金存进来，拿到 shares
        - 资金可以被协议不同模块调用
        - 用户通过份额间接享受多模块收益

        这里采用标准“份额池”思路，而不是为每个用户单独记账资产金额。

        为什么用 shares：
        - 更适合表达多用户共享资产池
        - 更适合把收益自然计入份额净值
        - 更适合扩展到未来的复合收益模型
    */
    /*
        ModuleBalance 记录某个业务模块在某个资产上的额度状态。
        allocated: 当前已经从 Vault 划拨给该模块、尚未归还的资金。
        enabled: 该模块是否被允许使用这个资产。
    */
    struct ModuleBalance {
        uint256 allocated;
        bool enabled;
    }

    // assetStates: 每个资产的总 shares、空闲资产、已分配资产等全局账本。
    mapping(address => MultiAssetAccounting.AssetState) public assetStates;
    // shareBalance: 用户在某个资产池里持有多少份额。
    mapping(address => mapping(address => uint256)) public shareBalance;
    // moduleBalances: 模块在某资产上的授权和已占用额度。
    mapping(address => mapping(address => ModuleBalance)) public moduleBalances;
    // supportedAssets: 哪些资产允许被存入 Vault。
    mapping(address => bool) public supportedAssets;

    event SupportedAssetUpdated(address indexed asset, bool supported);
    event ModuleUpdated(address indexed module, address indexed asset, bool enabled);
    event Deposited(address indexed user, address indexed asset, uint256 amount, uint256 shares);
    event Withdrawn(address indexed user, address indexed asset, uint256 shares, uint256 amount);
    event Allocated(address indexed module, address indexed asset, uint256 amount);
    event Returned(address indexed module, address indexed asset, uint256 amount);

    error UnsupportedAsset();
    error ModuleNotEnabled();
    error InsufficientShares();
    error InsufficientIdleLiquidity();

    /// @notice 初始化 Vault。
    /// @param initialOwner owner 地址。
    constructor(address initialOwner) Ownable(initialOwner) {}

    function setSupportedAsset(address asset, bool supported) external onlyOwner {
        supportedAssets[asset] = supported;
        emit SupportedAssetUpdated(asset, supported);
    }

    function setModule(address module, address asset, bool enabled) external onlyOwner {
        moduleBalances[module][asset].enabled = enabled;
        emit ModuleUpdated(module, asset, enabled);
    }

    function deposit(address asset, uint256 amount) external returns (uint256 shares) {
        /*
            存款份额公式：

                shares = amount * totalShares / totalAssets

            特殊情况：
            - 如果池子是空的，就按 1:1 发行 shares

            中文理解：
            - shares 不是固定面值凭证
            - 它代表你在整个池子里的比例
            - 当池子收益增长时，单份 share 对应的资产会变多
        */
        _requireSupported(asset);
        MultiAssetAccounting.AssetState storage state = assetStates[asset];
        shares = state.previewDeposit(amount);
        state.totalShares += shares;
        state.idleAssets += amount;
        shareBalance[asset][msg.sender] += shares;
        asset.safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, asset, amount, shares);
    }

    function withdraw(address asset, uint256 shares) external returns (uint256 amount) {
        _requireSupported(asset);
        MultiAssetAccounting.AssetState storage state = assetStates[asset];
        uint256 userShares = shareBalance[asset][msg.sender];
        if (userShares < shares) revert InsufficientShares();
        amount = state.previewWithdraw(shares);
        if (state.idleAssets < amount) revert InsufficientIdleLiquidity();
        shareBalance[asset][msg.sender] = userShares - shares;
        state.totalShares -= shares;
        state.idleAssets -= amount;
        asset.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, asset, shares, amount);
    }

    function allocateToModule(address module, address asset, uint256 amount) external onlyOwner {
        /*
            这是 Vault 和其他业务模块的连接点。

            中文流程：
            1. Vault 减少 idleAssets
            2. Vault 增加 allocatedAssets
            3. 实际把 token 转给业务模块

            利用率会因此上升：

                utilization = allocatedAssets / totalAssets

            这个指标本质上是在回答：
            “现在有多少 Vault 资金已经被业务模块占用？”
        */
        _requireSupported(asset);
        ModuleBalance storage moduleBalance = moduleBalances[module][asset];
        if (!moduleBalance.enabled) revert ModuleNotEnabled();
        MultiAssetAccounting.AssetState storage state = assetStates[asset];
        if (state.idleAssets < amount) revert InsufficientIdleLiquidity();
        state.idleAssets -= amount;
        state.allocatedAssets += amount;
        moduleBalance.allocated += amount;
        asset.safeTransfer(module, amount);
        emit Allocated(module, asset, amount);
    }

    function returnFromModule(address module, address asset, uint256 amount) external {
        _requireSupported(asset);
        if (msg.sender != module && msg.sender != owner) revert NotOwner();
        ModuleBalance storage moduleBalance = moduleBalances[module][asset];
        uint256 allocated = moduleBalance.allocated;
        if (allocated < amount) amount = allocated;
        moduleBalance.allocated = allocated - amount;
        MultiAssetAccounting.AssetState storage state = assetStates[asset];
        state.allocatedAssets -= amount;
        state.idleAssets += amount;
        asset.safeTransferFrom(module, address(this), amount);
        emit Returned(module, asset, amount);
    }

    function utilizationRate(address asset) external view returns (uint256) {
        return assetStates[asset].utilizationRate();
    }

    function totalAssets(address asset) external view returns (uint256) {
        return assetStates[asset].totalAssets();
    }

    function previewDeposit(address asset, uint256 amount) external view returns (uint256) {
        return assetStates[asset].previewDeposit(amount);
    }

    function previewWithdraw(address asset, uint256 shares) external view returns (uint256) {
        return assetStates[asset].previewWithdraw(shares);
    }

    function _requireSupported(address asset) internal view {
        if (!supportedAssets[asset]) revert UnsupportedAsset();
    }
}
