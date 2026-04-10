// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {IBondDepository} from "../interfaces/IBondDepository.sol";
import {IBondPricing} from "../interfaces/IBondPricing.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {IRTKToken} from "../interfaces/IRTKToken.sol";
import {BondTreasury} from "./BondTreasury.sol";

contract BondDepository is Ownable, IBondDepository {
    using SafeTransfer for address;

    /*
        债券模块的目标不是做“短期高 APR 活动”，而是做协议资产负债管理。

        中文直觉：
        - 用户拿稳定币或 LP 资产来买协议债券
        - 协议给用户一个折价 RTK 承诺
        - 这些支付资产会进入协议 Treasury

        这样协议就能慢慢把外部流动性和稳定资产变成自己控制的资产。
    */
    // VESTING_DURATION: 债券购买后需要线性释放的时间长度。
    uint256 public constant VESTING_DURATION = 5 days;
    // BPS: basis points 分母。
    uint256 public constant BPS = 10_000;

    /*
        BondMarket 是某条债券市场的参数。
        enabled: 当前市场是否开放购买。
        quoteAsset: 用户拿什么资产来买债券。
        discountBps: 相对 RTK 市价的折价比例。
        capacity: 该市场最多能卖出多少 RTK 名义额度。
        sold: 当前已卖出的总 payout。
        controlVariable: 定价模型调节参数。
        acceptsLP: 是否允许用 LP 资产购买，当前主要作为扩展位。
    */
    struct BondMarket {
        bool enabled;
        address quoteAsset;
        uint256 discountBps;
        uint256 capacity;
        uint256 sold;
        uint256 controlVariable;
        bool acceptsLP;
    }

    /*
        Note 是用户买债后生成的一张“待释放凭证”。
        payout: 最终总共可领取的 RTK。
        createdAt: 买入时间。
        vestingEnd: 完全释放时间。
        redeemed: 已经领取过的部分。
    */
    struct Note {
        uint256 payout;
        uint256 createdAt;
        uint256 vestingEnd;
        uint256 redeemed;
    }

    // rtk: 到期/赎回时要发给用户的协议代币。
    IRTKToken public immutable rtk;
    // oracle: RTK 市价来源，债券价格围绕这里做折价。
    IPriceOracle public immutable oracle;
    // pricing: 债券定价模型。
    IBondPricing public pricing;
    // treasury: 用户支付的 quote asset 最终进入的协议金库。
    BondTreasury public immutable treasury;

    // nextBondId: 新市场自增编号。
    uint256 public nextBondId;
    // bondMarkets: bondId => 市场参数。
    mapping(uint256 => BondMarket) public bondMarkets;
    // notes: 用户地址 => 它名下所有债券释放记录。
    mapping(address => Note[]) public notes;

    event PricingUpdated(address indexed pricing);
    event BondMarketCreated(
        uint256 indexed bondId,
        address indexed quoteAsset,
        uint256 discountBps,
        uint256 capacity,
        uint256 controlVariable,
        bool acceptsLP
    );
    event BondMarketUpdated(
        uint256 indexed bondId,
        uint256 discountBps,
        uint256 capacity,
        uint256 controlVariable,
        bool enabled
    );
    event BondPurchased(
        uint256 indexed bondId,
        address indexed user,
        uint256 amountIn,
        uint256 payout,
        uint256 vestingEnd
    );
    event BondRedeemed(address indexed user, uint256 amount);

    error InvalidBond();
    error BondDisabled();
    error PriceTooHigh();
    error CapacityExceeded();
    error NothingToRedeem();

    constructor(
        address initialOwner,
        IRTKToken rtk_,
        IPriceOracle oracle_,
        IBondPricing pricing_,
        BondTreasury treasury_
    ) Ownable(initialOwner) {
        rtk = rtk_;
        oracle = oracle_;
        pricing = pricing_;
        treasury = treasury_;
    }

    /// @notice 更换债券定价模型。
    /// @param pricing_ 新的定价模型地址。
    function setPricing(IBondPricing pricing_) external onlyOwner {
        pricing = pricing_;
        emit PricingUpdated(address(pricing_));
    }

    /// @notice 创建一条新的债券销售市场。
    /// @param quoteAsset 用户支付时使用的资产。
    /// @param discountBps 相对 RTK 市价的折价比例。
    /// @param capacity 该市场最大可卖出的 payout 总量。
    /// @param controlVariable 定价控制参数。
    /// @param acceptsLP 是否允许 LP 资产，当前更多是预留标记。
    /// @return bondId 新创建市场的编号。
    function createBondMarket(
        address quoteAsset,
        uint256 discountBps,
        uint256 capacity,
        uint256 controlVariable,
        bool acceptsLP
    ) external onlyOwner returns (uint256 bondId) {
        bondId = ++nextBondId;
        bondMarkets[bondId] = BondMarket({
            enabled: true,
            quoteAsset: quoteAsset,
            discountBps: discountBps,
            capacity: capacity,
            sold: 0,
            controlVariable: controlVariable,
            acceptsLP: acceptsLP
        });

        emit BondMarketCreated(bondId, quoteAsset, discountBps, capacity, controlVariable, acceptsLP);
    }

    /// @notice 修改已有债券市场参数。
    /// @param bondId 要修改的市场编号。
    /// @param discountBps 新折价。
    /// @param capacity 新容量。
    /// @param controlVariable 新控制变量。
    /// @param enabled 是否启用该市场。
    function setBondMarket(
        uint256 bondId,
        uint256 discountBps,
        uint256 capacity,
        uint256 controlVariable,
        bool enabled
    ) external onlyOwner {
        BondMarket storage market = _requireBond(bondId);
        market.discountBps = discountBps;
        market.capacity = capacity;
        market.controlVariable = controlVariable;
        market.enabled = enabled;

        emit BondMarketUpdated(bondId, discountBps, capacity, controlVariable, enabled);
    }

    /// @notice 购买债券，换取一张未来线性释放 RTK 的 note。
    /// @param bondId 要购买的市场编号。
    /// @param amount 用户支付的 quote asset 数量。
    /// @param maxPrice 用户可接受的最高债券价格，用于防止滑点/治理改价。
    /// @return payout 最终获得的 RTK 总额度。
    /// @return vestingEnd 完全释放时间。
    function purchase(uint256 bondId, uint256 amount, uint256 maxPrice)
        external
        returns (uint256 payout, uint256 vestingEnd)
    {
        /*
            债券买入的核心公式：

                payout = amountIn / bondPrice

            当前为了适配 token 精度写成：

                payout = amount * 1e18 / price

            中文解释：
            - 债券价格越低，用户能拿到的 RTK 越多
            - 折价本质上是协议用未来 RTK 换当前流动性
        */
        BondMarket storage market = _requireBond(bondId);
        if (!market.enabled) revert BondDisabled();

        uint256 price_ = bondPrice(bondId);
        if (price_ > maxPrice) revert PriceTooHigh();

        payout = amount * 1e18 / price_;
        uint256 newSold = market.sold + payout;
        if (market.capacity != 0 && newSold > market.capacity) revert CapacityExceeded();
        market.sold = newSold;

        market.quoteAsset.safeTransferFrom(msg.sender, address(this), amount);
        market.quoteAsset.safeApprove(address(treasury), 0);
        market.quoteAsset.safeApprove(address(treasury), amount);
        treasury.deposit(market.quoteAsset, amount);

        vestingEnd = block.timestamp + VESTING_DURATION;
        notes[msg.sender].push(Note({
            payout: payout,
            createdAt: block.timestamp,
            vestingEnd: vestingEnd,
            redeemed: 0
        }));

        emit BondPurchased(bondId, msg.sender, amount, payout, vestingEnd);
    }

    /// @notice 领取某个用户当前已经线性释放出来的 RTK。
    /// @dev 会遍历该用户的所有 notes，把“已释放但未领取”的部分累加起来一起 mint。
    /// @param user 要领取的用户地址。
    /// @return rtkAmount 本次实际领取到的 RTK 数量。
    function redeem(address user) external returns (uint256 rtkAmount) {
        Note[] storage userNotes = notes[user];
        uint256 length = userNotes.length;

        for (uint256 i = 0; i < length; ++i) {
            Note storage note = userNotes[i];
            uint256 vested = _vestedAmount(note);
            if (vested <= note.redeemed) continue;
            uint256 claimable = vested - note.redeemed;
            note.redeemed = vested;
            rtkAmount += claimable;
        }

        if (rtkAmount == 0) revert NothingToRedeem();
        rtk.mint(user, rtkAmount);

        emit BondRedeemed(user, rtkAmount);
    }

    /// @notice 读取某条债券市场当前的价格。
    /// @param bondId 债券市场编号。
    /// @return 当前价格，通常理解为“每 1 RTK 需要支付多少 quote asset”。
    function bondPrice(uint256 bondId) public view returns (uint256) {
        BondMarket storage market = _requireBond(bondId);
        (uint256 marketPrice,) = oracle.getPrice(address(rtk));
        return pricing.price(market.quoteAsset, marketPrice, market.discountBps, market.controlVariable);
    }

    /// @notice 查看某条债券市场当前配置的折价比例。
    /// @param bondId 债券市场编号。
    /// @return 该市场的 discountBps。
    function bondDiscount(uint256 bondId) external view returns (uint256) {
        return _requireBond(bondId).discountBps;
    }

    /// @notice 返回某个用户名下债券 note 的数量。
    /// @param user 用户地址。
    /// @return note 数量。
    function notesCount(address user) external view returns (uint256) {
        return notes[user].length;
    }

    function _vestedAmount(Note storage note) internal view returns (uint256) {
        /*
            线性 vesting：

                vested = payout * elapsed / duration

            中文解释：
            - 奖励不是立刻全部释放
            - 而是随着时间线性解锁
            - 这样可以降低债券买入后立刻抛售的压力
        */
        if (block.timestamp >= note.vestingEnd) return note.payout;
        uint256 elapsed = block.timestamp - note.createdAt;
        uint256 duration = note.vestingEnd - note.createdAt;
        return note.payout * elapsed / duration;
    }

    /// @notice 校验某个 bondId 是否存在，并返回对应市场。
    /// @param bondId 债券市场编号。
    /// @return market 对应的债券市场存储引用。
    function _requireBond(uint256 bondId) internal view returns (BondMarket storage market) {
        market = bondMarkets[bondId];
        if (market.quoteAsset == address(0)) revert InvalidBond();
    }
}
