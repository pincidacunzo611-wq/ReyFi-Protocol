// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {IOptionsMarket} from "../interfaces/IOptionsMarket.sol";
import {IOptionsPricing} from "../interfaces/IOptionsPricing.sol";
import {OptionsVault} from "./OptionsVault.sol";
import {OptionsSettlement} from "./OptionsSettlement.sol";
import {FeeDistributor} from "../core/FeeDistributor.sol";

contract OptionsMarket is Ownable, IOptionsMarket {
    using SafeTransfer for address;

    /*
        OptionsMarket 是期权买方入口。

        它负责：
        - 计算 premium
        - 收 premium
        - 锁卖方流动性
        - 记录买方仓位
        - 行权与到期结算

        中文直觉：
        买方先付一笔固定成本，换取未来非线性收益权利。
    */
    /*
        OptionPosition 是买方期权仓位。
        buyer: 买方地址。
        underlying: 标的资产。
        settlementAsset: 结算资产。
        strikePrice: 行权价。
        expiry: 到期时间。
        amount: 合约数量/名义规模。
        premiumPaid: 买入时支付的总权利金。
        reservedLiquidity: 为这张期权预留的最大赔付流动性。
        isCall: true 为看涨，false 为看跌。
        exercised: 是否已经主动行权。
        settled: 是否已经终态结算。
    */
    struct OptionPosition {
        address buyer;
        address underlying;
        address settlementAsset;
        uint256 strikePrice;
        uint256 expiry;
        uint256 amount;
        uint256 premiumPaid;
        uint256 reservedLiquidity;
        bool isCall;
        bool exercised;
        bool settled;
    }

    // PurchaseContext: 买入时拆出的费用和锁仓量，减少主流程复杂度。
    struct PurchaseContext {
        uint256 premiumAmount;
        uint256 feeAmount;
        uint256 vaultPremium;
        uint256 reservedLiquidity;
    }

    // oracle: 标的价格来源。
    IPriceOracle public immutable oracle;
    // pricingModel: 期权定价模型。
    IOptionsPricing public pricingModel;
    // optionsVault: 卖方/LP 的流动性池，负责锁仓和赔付。
    OptionsVault public immutable optionsVault;
    // settlementEngine: 到期或行权时的收益计算器。
    OptionsSettlement public immutable settlementEngine;
    // feeDistributor: 权利金中的协议手续费分发器。
    FeeDistributor public immutable feeDistributor;

    // nextOptionId: 下一个期权仓位编号。
    uint256 public nextOptionId;
    // protocolFeeBps: 权利金中抽给协议的比例。
    uint256 public protocolFeeBps = 500;
    // options: optionId => 期权仓位详情。
    mapping(uint256 => OptionPosition) public options;
    // userOptions: 用户持有过哪些 optionId。
    mapping(address => uint256[]) internal userOptions;

    event PricingModelUpdated(address indexed pricingModel);
    event ProtocolFeeUpdated(uint256 protocolFeeBps);
    event OptionPurchased(
        uint256 indexed optionId,
        address indexed buyer,
        address indexed underlying,
        address settlementAsset,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount,
        uint256 premiumPaid
    );
    event OptionExercised(uint256 indexed optionId, uint256 payout);
    event OptionSettled(uint256 indexed optionId);

    error InvalidExpiry();
    error InvalidOption();
    error NotOptionBuyer();
    error AlreadyHandled();
    error NotExpired();
    error Expired();

    constructor(
        address initialOwner,
        IPriceOracle oracle_,
        IOptionsPricing pricingModel_,
        OptionsVault optionsVault_,
        OptionsSettlement settlementEngine_,
        FeeDistributor feeDistributor_
    ) Ownable(initialOwner) {
        oracle = oracle_;
        pricingModel = pricingModel_;
        optionsVault = optionsVault_;
        settlementEngine = settlementEngine_;
        feeDistributor = feeDistributor_;
    }

    /// @notice 更换期权定价模型。
    /// @param pricingModel_ 新的定价模型地址。
    function setPricingModel(IOptionsPricing pricingModel_) external onlyOwner {
        pricingModel = pricingModel_;
        emit PricingModelUpdated(address(pricingModel_));
    }

    /// @notice 设置权利金里抽给协议的手续费比例。
    /// @param protocolFeeBps_ 新的手续费比例，单位 bps。
    function setProtocolFeeBps(uint256 protocolFeeBps_) external onlyOwner {
        protocolFeeBps = protocolFeeBps_;
        emit ProtocolFeeUpdated(protocolFeeBps_);
    }

    /// @notice 买入一张期权。
    /// @param underlying 标的资产。
    /// @param strikePrice 行权价。
    /// @param expiry 到期时间。
    /// @param isCall true 表示看涨期权，false 表示看跌期权。
    /// @param amount 名义规模。
    /// @param settlementAsset 支付权利金和结算赔付所用的资产。
    /// @return optionId 新建期权仓位编号。
    function buyOption(
        address underlying,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount,
        address settlementAsset
    ) external returns (uint256 optionId) {
        if (expiry <= block.timestamp) revert InvalidExpiry();

        PurchaseContext memory ctx = _preparePurchase(underlying, strikePrice, expiry, isCall, amount);
        _collectPremiumAndLockLiquidity(settlementAsset, ctx);

        optionId = ++nextOptionId;
        options[optionId] = OptionPosition({
            buyer: msg.sender,
            underlying: underlying,
            settlementAsset: settlementAsset,
            strikePrice: strikePrice,
            expiry: expiry,
            amount: amount,
            premiumPaid: ctx.premiumAmount,
            reservedLiquidity: ctx.reservedLiquidity,
            isCall: isCall,
            exercised: false,
            settled: false
        });
        userOptions[msg.sender].push(optionId);

        emit OptionPurchased(
            optionId,
            msg.sender,
            underlying,
            settlementAsset,
            strikePrice,
            expiry,
            isCall,
            amount,
            ctx.premiumAmount
        );
    }

    /// @notice 在到期前行权一张期权。
    /// @param optionId 要行权的期权编号。
    function exerciseOption(uint256 optionId) external {
        OptionPosition storage option = _requireOption(optionId);
        if (option.buyer != msg.sender) revert NotOptionBuyer();
        if (block.timestamp > option.expiry) revert Expired();
        if (option.exercised || option.settled) revert AlreadyHandled();

        (uint256 payout,) =
            settlementEngine.settlementValue(option.underlying, option.strikePrice, option.isCall, option.amount);
        option.exercised = true;
        option.settled = true;

        optionsVault.unlockLiquidity(option.settlementAsset, option.reservedLiquidity);
        if (payout != 0) {
            optionsVault.payOut(option.settlementAsset, option.buyer, payout);
        }

        emit OptionExercised(optionId, payout);
    }

    /// @notice 把一张已到期的期权做无行权结算，释放占用流动性。
    /// @param optionId 要结算的期权编号。
    function settleExpired(uint256 optionId) external {
        OptionPosition storage option = _requireOption(optionId);
        if (block.timestamp < option.expiry) revert NotExpired();
        if (option.exercised || option.settled) revert AlreadyHandled();

        option.settled = true;
        optionsVault.unlockLiquidity(option.settlementAsset, option.reservedLiquidity);

        emit OptionSettled(optionId);
    }

    /// @notice 读取某张期权在当前参数下的权利金。
    /// @param underlying 标的资产。
    /// @param strikePrice 行权价。
    /// @param expiry 到期时间。
    /// @param isCall 看涨还是看跌。
    /// @param amount 名义规模。
    /// @return 权利金价格。
    function premium(
        address underlying,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount
    ) public view returns (uint256) {
        (uint256 spotPrice,) = oracle.getPrice(underlying);
        return pricingModel.premium(underlying, spotPrice, strikePrice, expiry, isCall, amount);
    }

    /// @notice 返回某个用户所有期权仓位编号。
    /// @param user 用户地址。
    /// @return optionId 数组。
    function getUserOptions(address user) external view returns (uint256[] memory) {
        return userOptions[user];
    }

    function _preparePurchase(
        address underlying,
        uint256 strikePrice,
        uint256 expiry,
        bool isCall,
        uint256 amount
    ) internal view returns (PurchaseContext memory ctx) {
        /*
            买入流程：
            1. 定价
            2. 拆 fee
            3. premium 主体进入 OptionsVault
            4. 为潜在赔付锁定流动性
            5. 记录 OptionPosition

            这里预留的最大赔付用的是一个简化上界。

            中文理解：
            - 即使期权未来大幅价内，Vault 也要预先有能力赔付
            - 锁仓的意义就是保证履约能力
        */
        ctx.premiumAmount = premium(underlying, strikePrice, expiry, isCall, amount);
        ctx.feeAmount = ctx.premiumAmount * protocolFeeBps / 10_000;
        ctx.vaultPremium = ctx.premiumAmount - ctx.feeAmount;
        ctx.reservedLiquidity = _maxPayout(strikePrice, amount);
    }

    /// @notice 收取权利金，并把需要赔付的最大流动性锁起来。
    /// @param settlementAsset 结算资产。
    /// @param ctx 预先算好的权利金、费用、锁仓数据。
    function _collectPremiumAndLockLiquidity(address settlementAsset, PurchaseContext memory ctx) internal {
        settlementAsset.safeTransferFrom(msg.sender, address(this), ctx.premiumAmount);
        if (ctx.feeAmount != 0) {
            settlementAsset.safeApprove(address(feeDistributor), 0);
            settlementAsset.safeApprove(address(feeDistributor), ctx.feeAmount);
            feeDistributor.notifyFeeReceived(settlementAsset, ctx.feeAmount);
        }
        if (ctx.vaultPremium != 0) {
            settlementAsset.safeApprove(address(optionsVault), 0);
            settlementAsset.safeApprove(address(optionsVault), ctx.vaultPremium);
            optionsVault.capturePremium(settlementAsset, ctx.vaultPremium);
        }
        optionsVault.lockLiquidity(settlementAsset, ctx.reservedLiquidity);
    }

    /// @notice 估算一张期权理论上的最大赔付。
    /// @param strikePrice 行权价。
    /// @param amount 名义规模。
    /// @return 最大赔付金额。
    function _maxPayout(uint256 strikePrice, uint256 amount) internal pure returns (uint256) {
        return strikePrice * amount / 1e8;
    }

    /// @notice 校验某个期权编号是否存在，并返回对应仓位。
    /// @param optionId 期权编号。
    /// @return option 对应的期权仓位。
    function _requireOption(uint256 optionId) internal view returns (OptionPosition storage option) {
        option = options[optionId];
        if (option.buyer == address(0)) revert InvalidOption();
    }
}
