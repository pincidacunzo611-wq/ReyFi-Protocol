// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";

contract MarginAccount is Ownable {
    using SafeTransfer for address;

    /*
        MarginAccount 是杠杆系统的保证金账本。

        它只关心：
        - 某个用户在某个资产上还有多少保证金
        - 哪些管理器可以替用户增减保证金

        中文理解：
        它不是仓位引擎，而是“资产托管和记账模块”。

        这样做的好处：
        - 仓位逻辑和资金逻辑分离
        - 后续更容易扩展多个杠杆产品共用同一套保证金账户
    */
    // balances: 用户 => 资产 => 当前记账中的保证金余额。
    mapping(address => mapping(address => uint256)) public balances;
    // authorizedManagers: 哪些管理器合约可以代表用户增减保证金。
    mapping(address => bool) public authorizedManagers;

    event ManagerUpdated(address indexed manager, bool authorized);
    event Deposited(address indexed user, address indexed asset, uint256 amount);
    event Withdrawn(address indexed user, address indexed asset, uint256 amount, address indexed to);

    error Unauthorized();
    error InsufficientBalance();

    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice 限制只有被授权的管理器才能操作保证金账本。
    modifier onlyAuthorized() {
        if (!authorizedManagers[msg.sender]) revert Unauthorized();
        _;
    }

    /// @notice 设置某个地址是否可以作为保证金管理器。
    /// @param manager 管理器地址。
    /// @param authorized true 表示授权，false 表示撤销。
    function setManager(address manager, bool authorized) external onlyOwner {
        authorizedManagers[manager] = authorized;
        emit ManagerUpdated(manager, authorized);
    }

    /// @notice 代表某个用户把资产存入保证金账户。
    /// @param user 记账归属的用户。
    /// @param asset 存入的资产。
    /// @param amount 存入数量。
    function depositFor(address user, address asset, uint256 amount) external onlyAuthorized {
        balances[user][asset] += amount;
        asset.safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(user, asset, amount);
    }

    /// @notice 只做账本增加，不做真实转账。
    /// @dev 适合未来某些“资产已在合约内，只需要记账”的场景。
    /// @param user 用户地址。
    /// @param asset 资产地址。
    /// @param amount 增加数量。
    function credit(address user, address asset, uint256 amount) external onlyAuthorized {
        balances[user][asset] += amount;
        emit Deposited(user, asset, amount);
    }

    /// @notice 从某个用户保证金里扣减，并可选择转给外部地址。
    /// @param user 被扣减保证金的用户。
    /// @param asset 资产地址。
    /// @param amount 扣减数量。
    /// @param to 接收资产的地址；如果是 address(this)，则只做账本扣减不转出。
    function debit(address user, address asset, uint256 amount, address to) external onlyAuthorized {
        uint256 balance = balances[user][asset];
        if (balance < amount) revert InsufficientBalance();
        balances[user][asset] = balance - amount;
        if (to != address(this)) {
            asset.safeTransfer(to, amount);
        }
        emit Withdrawn(user, asset, amount, to);
    }

    /// @notice 把某个用户的保证金直接拉给当前管理器。
    /// @param user 用户地址。
    /// @param asset 资产地址。
    /// @param amount 拉取数量。
    function pullToManager(address user, address asset, uint256 amount) external onlyAuthorized {
        uint256 balance = balances[user][asset];
        if (balance < amount) revert InsufficientBalance();
        balances[user][asset] = balance - amount;
        asset.safeTransfer(msg.sender, amount);
        emit Withdrawn(user, asset, amount, msg.sender);
    }

    /// @notice 查看某个用户某种资产的保证金余额。
    /// @param user 用户地址。
    /// @param asset 资产地址。
    /// @return 当前余额。
    function balanceOf(address user, address asset) external view returns (uint256) {
        return balances[user][asset];
    }
}
