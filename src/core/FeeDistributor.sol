// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";

contract FeeDistributor is Ownable {
    using SafeTransfer for address;

    /*
        FeeDistributor 的作用是把“协议收入”重新分配到协议飞轮中。
        当前固定拆分：
        - 50% -> Vault 路径
        - 30% -> ve 路径
        - 10% -> Treasury
        - 10% -> Buyback

        中文理解：
        - 不是哪个模块赚的钱，就永远留在那个模块里
        - 而是统一进入协议分发器，再回流到长期价值承接位置
    */

    // 四路分发比例，单位 bps。
    uint256 public constant VAULT_BPS = 5000;
    uint256 public constant VERTK_BPS = 3000;
    uint256 public constant TREASURY_BPS = 1000;
    uint256 public constant BUYBACK_BPS = 1000;

    // 四条费用路径的接收地址。
    address public vaultReceiver;
    address public veReceiver;
    address public treasuryReceiver;
    address public buybackReceiver;

    // 某资产在四条路径上当前累计、尚未真正打出去的数量。
    mapping(address => uint256) public vaultAccrued;
    mapping(address => uint256) public veAccrued;
    mapping(address => uint256) public treasuryAccrued;
    mapping(address => uint256) public buybackAccrued;

    event ReceiversUpdated(address vaultReceiver, address veReceiver, address treasuryReceiver, address buybackReceiver);
    event FeesNotified(address indexed asset, uint256 amount);
    event Distributed(address indexed asset, uint256 vaultAmount, uint256 veAmount, uint256 treasuryAmount, uint256 buybackAmount);

    /// @notice 初始化费用分发器和四个默认接收地址。
    /// @param initialOwner owner 地址。
    /// @param vault_ Vault 路径接收地址。
    /// @param ve_ ve 路径接收地址。
    /// @param treasury_ Treasury 路径接收地址。
    /// @param buyback_ Buyback 路径接收地址。
    constructor(address initialOwner, address vault_, address ve_, address treasury_, address buyback_) Ownable(initialOwner) {
        _setReceivers(vault_, ve_, treasury_, buyback_);
    }

    /// @notice 更新四条费用分发路径的接收地址。
    /// @param vault_ Vault 路径接收地址。
    /// @param ve_ ve 路径接收地址。
    /// @param treasury_ Treasury 路径接收地址。
    /// @param buyback_ Buyback 路径接收地址。
    function setReceivers(address vault_, address ve_, address treasury_, address buyback_) external onlyOwner {
        _setReceivers(vault_, ve_, treasury_, buyback_);
    }

    /// @notice 通知分发器收到一笔新费用，并按固定比例先记账。
    /// @dev 这里先进入 accrued 账本，不是立刻打给四个接收地址。
    /// @param asset 费用资产。
    /// @param amount 费用数量。
    function notifyFeeReceived(address asset, uint256 amount) external {
        asset.safeTransferFrom(msg.sender, address(this), amount);
        vaultAccrued[asset] += amount * VAULT_BPS / 10_000;
        veAccrued[asset] += amount * VERTK_BPS / 10_000;
        treasuryAccrued[asset] += amount * TREASURY_BPS / 10_000;
        buybackAccrued[asset] += amount * BUYBACK_BPS / 10_000;
        emit FeesNotified(asset, amount);
    }

    /// @notice 把某种资产当前累计的四路费用真正打出去。
    /// @param asset 要分发的资产。
    function distribute(address asset) external {
        uint256 vaultAmount = vaultAccrued[asset];
        uint256 veAmount = veAccrued[asset];
        uint256 treasuryAmount = treasuryAccrued[asset];
        uint256 buybackAmount = buybackAccrued[asset];

        if (vaultAmount != 0) {
            vaultAccrued[asset] = 0;
            asset.safeTransfer(vaultReceiver, vaultAmount);
        }
        if (veAmount != 0) {
            veAccrued[asset] = 0;
            asset.safeTransfer(veReceiver, veAmount);
        }
        if (treasuryAmount != 0) {
            treasuryAccrued[asset] = 0;
            asset.safeTransfer(treasuryReceiver, treasuryAmount);
        }
        if (buybackAmount != 0) {
            buybackAccrued[asset] = 0;
            asset.safeTransfer(buybackReceiver, buybackAmount);
        }

        emit Distributed(asset, vaultAmount, veAmount, treasuryAmount, buybackAmount);
    }

    /// @notice 内部统一更新四个接收地址。
    /// @param vault_ Vault 接收地址。
    /// @param ve_ ve 接收地址。
    /// @param treasury_ Treasury 接收地址。
    /// @param buyback_ Buyback 接收地址。
    function _setReceivers(address vault_, address ve_, address treasury_, address buyback_) internal {
        vaultReceiver = vault_;
        veReceiver = ve_;
        treasuryReceiver = treasury_;
        buybackReceiver = buyback_;
        emit ReceiversUpdated(vault_, ve_, treasury_, buyback_);
    }
}
