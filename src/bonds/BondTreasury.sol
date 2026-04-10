// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";

contract BondTreasury is Ownable {
    using SafeTransfer for address;

    /*
        BondTreasury 是债券模块的资产承接层。

        用户买债券时交进来的资产不会停留在 BondDepository，
        而是进入 Treasury。

        中文理解：
        - Depository 负责“债券发行逻辑”
        - Treasury 负责“把买债券的钱收起来”

        这也是协议积累 POL 和稳定储备的起点。
    */
    // authorizedDepositories: 哪些债券发行器可以把用户支付的资产存进 Treasury。
    mapping(address => bool) public authorizedDepositories;
    // reserves: Treasury 当前持有的各类资产储备。
    mapping(address => uint256) public reserves;

    event DepositoryUpdated(address indexed depository, bool authorized);
    event AssetDeposited(address indexed asset, uint256 amount);
    event AssetWithdrawn(address indexed asset, uint256 amount, address indexed to);

    error Unauthorized();
    error InsufficientReserves();

    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice 限制只有授权的债券发行器可以向 Treasury 入金。
    modifier onlyAuthorized() {
        if (!authorizedDepositories[msg.sender]) revert Unauthorized();
        _;
    }

    /// @notice 设置某个 BondDepository 是否可向 Treasury 入金。
    /// @param depository 债券发行器地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setDepository(address depository, bool authorized) external onlyOwner {
        authorizedDepositories[depository] = authorized;
        emit DepositoryUpdated(depository, authorized);
    }

    /// @notice 接收债券购买资金，并记入储备。
    /// @param asset 入金资产。
    /// @param amount 入金数量。
    function deposit(address asset, uint256 amount) external onlyAuthorized {
        asset.safeTransferFrom(msg.sender, address(this), amount);
        reserves[asset] += amount;
        emit AssetDeposited(asset, amount);
    }

    /// @notice owner 从 Treasury 提取储备。
    /// @param asset 提取资产。
    /// @param amount 提取数量。
    /// @param to 接收地址。
    function withdraw(address asset, uint256 amount, address to) external onlyOwner {
        if (reserves[asset] < amount) revert InsufficientReserves();
        reserves[asset] -= amount;
        asset.safeTransfer(to, amount);
        emit AssetWithdrawn(asset, amount, to);
    }
}
