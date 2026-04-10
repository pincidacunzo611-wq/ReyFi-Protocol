// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {IPerpetualMarket} from "../interfaces/IPerpetualMarket.sol";
import {IFundingRate} from "../interfaces/IFundingRate.sol";
import {FuturesVault} from "./FuturesVault.sol";
import {FeeDistributor} from "../core/FeeDistributor.sol";

contract PerpetualMarket is Ownable, IPerpetualMarket {
    using SafeTransfer for address;

    /*
        PerpetualMarket 是永续期货主市场。

        它的主要职责：
        - 开仓
        - 平仓
        - 计算盈亏
        - 计算资金费
        - 跟 FuturesVault 做结算

        永续和普通杠杆现货的区别在于：
        - 它不一定真实买卖标的资产
        - 它维护的是“方向性名义敞口”
        - 收益来自标记价格变化，而不是实际持仓转手
    */
    uint256 public constant PRECISION = 1e18;
    uint256 public constant BPS = 10_000;

    /*
        MarketConfig 是每个永续市场的风险参数。
        enabled: 市场是否开启。
        maxLeverageBps: 最大允许杠杆。
        maintenanceMarginBps: 维持保证金率，决定何时可清算。
        feeBps: 开平仓手续费率。
        maxOpenInterest: 最大总持仓名义敞口。
    */
    struct MarketConfig {
        bool enabled;
        uint256 maxLeverageBps;
        uint256 maintenanceMarginBps;
        uint256 feeBps;
        uint256 maxOpenInterest;
    }

    /*
        Position 是单个永续仓位。
        account: 仓位所有者。
        indexToken: 标的资产。
        collateralToken: 保证金币种。
        collateralAmount: 扣完开仓费后，仓位里剩余的净保证金。
        reservedAmount: 从 FuturesVault 里锁住的对手方流动性。
        size: 名义仓位大小。
        entryPrice: 开仓价格。
        isLong: true 表示多头，false 表示空头。
        fundingEntryRate: 开仓时记录的资金费率基准。
        isOpen: 仓位是否仍处于打开状态。
    */
    struct Position {
        address account;
        address indexToken;
        address collateralToken;
        uint256 collateralAmount;
        uint256 reservedAmount;
        uint256 size;
        uint256 entryPrice;
        bool isLong;
        int256 fundingEntryRate;
        bool isOpen;
    }

    // OpenPositionContext: 开仓过程中临时计算出来的上下文，避免主函数局部变量过多。
    struct OpenPositionContext {
        uint256 price;
        uint256 netCollateral;
        uint256 reserveToLock;
        int256 fundingEntryRate;
    }

    // ClosePositionContext: 平仓结算阶段用到的中间变量打包。
    struct ClosePositionContext {
        uint256 price;
        int256 pnl;
        int256 fundingFee;
        uint256 releasedCollateral;
        uint256 unlockAmount;
        int256 settlement;
    }

    // oracle: 标记价格来源。
    IPriceOracle public immutable oracle;
    // fundingRateModel: 资金费模型，决定多空谁向谁付费。
    IFundingRate public fundingRateModel;
    // futuresVault: 对手方流动性池，负责锁仓、赔付、收走亏损。
    FuturesVault public immutable futuresVault;
    // feeDistributor: 永续手续费统一分发器。
    FeeDistributor public immutable feeDistributor;

    // marketConfigs: 标的资产 => 市场风控参数。
    mapping(address => MarketConfig) public marketConfigs;
    // positions: positionKey => 仓位数据。
    mapping(bytes32 => Position) public positions;
    // accountPositions: 用户当前和历史创建过的仓位 key 列表。
    mapping(address => bytes32[]) internal accountPositions;
    // long/shortOpenInterest: 每个市场当前多头/空头名义持仓总和。
    mapping(address => uint256) public longOpenInterest;
    mapping(address => uint256) public shortOpenInterest;

    event MarketConfigured(
        address indexed indexToken,
        uint256 maxLeverageBps,
        uint256 maintenanceMarginBps,
        uint256 feeBps,
        uint256 maxOpenInterest,
        bool enabled
    );
    event FundingRateModelUpdated(address indexed model);
    event PositionOpened(
        bytes32 indexed positionKey,
        address indexed account,
        address indexed indexToken,
        address collateralToken,
        uint256 collateralAmount,
        uint256 size,
        bool isLong,
        uint256 entryPrice
    );
    event PositionClosed(
        bytes32 indexed positionKey,
        address indexed account,
        int256 pnl,
        int256 fundingFee,
        uint256 closePrice
    );
    event PositionLiquidated(bytes32 indexed positionKey, address indexed account, address indexed liquidator, uint256 closePrice);

    error MarketDisabled();
    error InvalidLeverage();
    error PriceLimit();
    error PositionNotFound();
    error InvalidPositionOwner();
    error PositionHealthy();
    error OpenInterestExceeded();

    constructor(
        address initialOwner,
        IPriceOracle oracle_,
        IFundingRate fundingRateModel_,
        FuturesVault futuresVault_,
        FeeDistributor feeDistributor_
    ) Ownable(initialOwner) {
        oracle = oracle_;
        fundingRateModel = fundingRateModel_;
        futuresVault = futuresVault_;
        feeDistributor = feeDistributor_;
    }

    /// @notice 配置某个永续市场的风控参数。
    /// @param indexToken 标的资产。
    /// @param maxLeverageBps 最大杠杆。
    /// @param maintenanceMarginBps 维持保证金比例。
    /// @param feeBps 开平仓费率。
    /// @param maxOpenInterest 最大总持仓。
    /// @param enabled 是否启用该市场。
    function setMarketConfig(
        address indexToken,
        uint256 maxLeverageBps,
        uint256 maintenanceMarginBps,
        uint256 feeBps,
        uint256 maxOpenInterest,
        bool enabled
    ) external onlyOwner {
        marketConfigs[indexToken] = MarketConfig({
            enabled: enabled,
            maxLeverageBps: maxLeverageBps,
            maintenanceMarginBps: maintenanceMarginBps,
            feeBps: feeBps,
            maxOpenInterest: maxOpenInterest
        });

        emit MarketConfigured(indexToken, maxLeverageBps, maintenanceMarginBps, feeBps, maxOpenInterest, enabled);
    }

    /// @notice 更换资金费模型。
    /// @param fundingRateModel_ 新的资金费模型。
    function setFundingRateModel(IFundingRate fundingRateModel_) external onlyOwner {
        fundingRateModel = fundingRateModel_;
        emit FundingRateModelUpdated(address(fundingRateModel_));
    }

    /// @notice 开一个新的永续仓位。
    /// @param indexToken 标的资产。
    /// @param collateral 保证金币种。
    /// @param collateralAmount 保证金数量。
    /// @param sizeDelta 名义仓位大小。
    /// @param isLong true 表示做多，false 表示做空。
    /// @param acceptablePrice 用户可接受的最差成交价格。
    /// @return positionKey 新仓位的 key。
    function openPosition(
        address indexToken,
        address collateral,
        uint256 collateralAmount,
        uint256 sizeDelta,
        bool isLong,
        uint256 acceptablePrice
    ) external returns (bytes32 positionKey) {
        MarketConfig storage config = marketConfigs[indexToken];
        if (!config.enabled) revert MarketDisabled();

        OpenPositionContext memory ctx = _prepareOpenPosition(
            config,
            indexToken,
            collateral,
            collateralAmount,
            sizeDelta,
            isLong,
            acceptablePrice
        );

        positionKey = keccak256(abi.encodePacked(msg.sender, indexToken, collateral, isLong, block.timestamp, sizeDelta));
        _storeOpenPosition(positionKey, indexToken, collateral, sizeDelta, isLong, ctx);
        _updateOpenInterest(indexToken, sizeDelta, isLong, true);

        emit PositionOpened(positionKey, msg.sender, indexToken, collateral, ctx.netCollateral, sizeDelta, isLong, ctx.price);
    }

    /// @notice 平掉一个永续仓位，可以部分平仓。
    /// @param positionKey 仓位 key。
    /// @param sizeDelta 要平掉的名义数量，传 0 或超出剩余仓位时会按全平处理。
    /// @param acceptablePrice 用户可接受的最差平仓价格。
    function closePosition(bytes32 positionKey, uint256 sizeDelta, uint256 acceptablePrice) external {
        Position storage position = _requirePosition(positionKey);
        if (position.account != msg.sender) revert InvalidPositionOwner();
        _closePosition(positionKey, position, sizeDelta, acceptablePrice, msg.sender, false);
    }

    /// @notice 清算一个低健康度永续仓位。
    /// @param account 该仓位的所有者。
    /// @param positionKey 仓位 key。
    function liquidatePosition(address account, bytes32 positionKey) external {
        Position storage position = _requirePosition(positionKey);
        if (position.account != account) revert InvalidPositionOwner();
        if (_healthFactor(position) >= PRECISION) revert PositionHealthy();
        _closePosition(positionKey, position, position.size, 0, msg.sender, true);
    }

    /// @notice 查看某个标的当前资金费率。
    /// @param indexToken 标的资产。
    /// @return 当前资金费率。
    function fundingRate(address indexToken) external view returns (int256) {
        return fundingRateModel.currentRate(indexToken);
    }

    /// @notice 获取某个用户全部仓位 key。
    /// @param account 用户地址。
    /// @return 该用户的仓位 key 数组。
    function getAccountPositions(address account) external view returns (bytes32[] memory) {
        return accountPositions[account];
    }

    /// @notice 读取某个仓位详情。
    /// @param positionKey 仓位 key。
    /// @return 仓位结构体。
    function getPosition(bytes32 positionKey) external view returns (Position memory) {
        return positions[positionKey];
    }

    /// @notice 查看某个仓位健康度。
    /// @param positionKey 仓位 key。
    /// @return 健康度，1e18 代表 1.0。
    function healthFactor(bytes32 positionKey) external view returns (uint256) {
        Position storage position = positions[positionKey];
        if (!position.isOpen) return type(uint256).max;
        return _healthFactor(position);
    }

    function _prepareOpenPosition(
        MarketConfig storage config,
        address indexToken,
        address collateral,
        uint256 collateralAmount,
        uint256 sizeDelta,
        bool isLong,
        uint256 acceptablePrice
    ) internal returns (OpenPositionContext memory ctx) {
        ctx.price = _validateOpenPosition(config, indexToken, collateralAmount, sizeDelta, isLong, acceptablePrice);
        collateral.safeTransferFrom(msg.sender, address(this), collateralAmount);
        (ctx.netCollateral, ctx.reserveToLock) =
            _collectOpenPositionFeesAndReserve(collateral, collateralAmount, sizeDelta, config.feeBps);
        ctx.fundingEntryRate = fundingRateModel.currentRate(indexToken);
    }

    function _validateOpenPosition(
        MarketConfig storage config,
        address indexToken,
        uint256 collateralAmount,
        uint256 sizeDelta,
        bool isLong,
        uint256 acceptablePrice
    ) internal view returns (uint256 price) {
        /*
            开仓关键约束：

                sizeDelta <= collateralAmount * maxLeverage

            中文解释：
            - 抵押越少，可开的名义仓位越小
            - maxLeverage 限制最大风险暴露

            这里的 collateralAmount 是保证金，
            sizeDelta 是仓位名义规模，不是用户实际支付的金额。
        */
        (price,) = oracle.getPrice(indexToken);
        if (isLong) {
            if (price > acceptablePrice) revert PriceLimit();
        } else {
            if (price < acceptablePrice) revert PriceLimit();
        }

        uint256 notionalLimit = collateralAmount * config.maxLeverageBps / BPS;
        if (sizeDelta > notionalLimit) revert InvalidLeverage();

        uint256 nextOpenInterest = sizeDelta + (isLong ? longOpenInterest[indexToken] : shortOpenInterest[indexToken]);
        if (config.maxOpenInterest != 0 && nextOpenInterest > config.maxOpenInterest) revert OpenInterestExceeded();
    }

    function _collectOpenPositionFeesAndReserve(
        address collateral,
        uint256 collateralAmount,
        uint256 sizeDelta,
        uint256 feeBps
    ) internal returns (uint256 netCollateral, uint256 reserveToLock) {
        uint256 feeAmount = sizeDelta * feeBps / BPS;
        if (feeAmount != 0) {
            collateral.safeApprove(address(feeDistributor), 0);
            collateral.safeApprove(address(feeDistributor), feeAmount);
            feeDistributor.notifyFeeReceived(collateral, feeAmount);
        }

        netCollateral = collateralAmount - feeAmount;
        reserveToLock = sizeDelta > netCollateral ? sizeDelta - netCollateral : 0;
        if (reserveToLock != 0) {
            futuresVault.lockLiquidity(collateral, reserveToLock);
        }
    }

    function _storeOpenPosition(
        bytes32 positionKey,
        address indexToken,
        address collateral,
        uint256 sizeDelta,
        bool isLong,
        OpenPositionContext memory ctx
    ) internal {
        positions[positionKey] = Position({
            account: msg.sender,
            indexToken: indexToken,
            collateralToken: collateral,
            collateralAmount: ctx.netCollateral,
            reservedAmount: ctx.reserveToLock,
            size: sizeDelta,
            entryPrice: ctx.price,
            isLong: isLong,
            fundingEntryRate: ctx.fundingEntryRate,
            isOpen: true
        });
        accountPositions[msg.sender].push(positionKey);
    }

    function _closePosition(
        bytes32 positionKey,
        Position storage position,
        uint256 sizeDelta,
        uint256 acceptablePrice,
        address receiver,
        bool isLiquidation
    ) internal {
        if (sizeDelta == 0 || sizeDelta > position.size) sizeDelta = position.size;

        ClosePositionContext memory ctx = _prepareClosePosition(position, sizeDelta, acceptablePrice, isLiquidation);
        _settleClosePosition(position, receiver, ctx);

        position.collateralAmount -= ctx.releasedCollateral;
        position.reservedAmount -= ctx.unlockAmount;
        position.size -= sizeDelta;

        _updateOpenInterest(position.indexToken, sizeDelta, position.isLong, false);

        if (position.size == 0) {
            position.isOpen = false;
        }

        if (isLiquidation) {
            emit PositionLiquidated(positionKey, position.account, receiver, ctx.price);
        } else {
            emit PositionClosed(positionKey, position.account, ctx.pnl, ctx.fundingFee, ctx.price);
        }
    }

    function _prepareClosePosition(
        Position storage position,
        uint256 sizeDelta,
        uint256 acceptablePrice,
        bool isLiquidation
    ) internal returns (ClosePositionContext memory ctx) {
        (ctx.price,) = oracle.getPrice(position.indexToken);
        _validateClosePrice(position, ctx.price, acceptablePrice, isLiquidation);

        ctx.pnl = _calculatePnl(position, ctx.price, sizeDelta);
        ctx.fundingFee = _fundingFee(position, sizeDelta);
        ctx.releasedCollateral = position.collateralAmount * sizeDelta / position.size;
        ctx.unlockAmount = position.reservedAmount * sizeDelta / position.size;
        if (ctx.unlockAmount != 0) {
            futuresVault.unlockLiquidity(position.collateralToken, ctx.unlockAmount);
        }
        ctx.settlement = int256(ctx.releasedCollateral) + ctx.pnl - ctx.fundingFee;
    }

    function _validateClosePrice(
        Position storage position,
        uint256 price,
        uint256 acceptablePrice,
        bool isLiquidation
    ) internal view {
        if (isLiquidation) return;

        if (position.isLong) {
            if (price < acceptablePrice) revert PriceLimit();
        } else {
            if (price > acceptablePrice) revert PriceLimit();
        }
    }

    function _settleClosePosition(
        Position storage position,
        address receiver,
        ClosePositionContext memory ctx
    ) internal {
        if (ctx.settlement > 0) {
            _payPositiveSettlement(position, receiver, ctx.releasedCollateral, uint256(ctx.settlement));
        } else if (ctx.releasedCollateral != 0) {
            _captureVaultProfit(position.collateralToken, ctx.releasedCollateral);
        }
    }

    function _payPositiveSettlement(
        Position storage position,
        address receiver,
        uint256 releasedCollateral,
        uint256 settlementAmount
    ) internal {
        uint256 payoutFromCollateral = settlementAmount > releasedCollateral ? releasedCollateral : settlementAmount;
        uint256 payoutFromVault = settlementAmount > releasedCollateral ? settlementAmount - releasedCollateral : 0;

        if (payoutFromCollateral != 0) {
            position.collateralToken.safeTransfer(receiver, payoutFromCollateral);
        }
        if (payoutFromVault != 0) {
            futuresVault.payOut(position.collateralToken, receiver, payoutFromVault);
        }

        uint256 collateralLoss = releasedCollateral - payoutFromCollateral;
        if (collateralLoss != 0) {
            _captureVaultProfit(position.collateralToken, collateralLoss);
        }
    }

    function _captureVaultProfit(address collateralToken, uint256 amount) internal {
        collateralToken.safeApprove(address(futuresVault), 0);
        collateralToken.safeApprove(address(futuresVault), amount);
        futuresVault.captureProfit(collateralToken, amount);
    }

    function _calculatePnl(Position storage position, uint256 price, uint256 sizeDelta) internal view returns (int256) {
        /*
            简化的未实现盈亏公式：

                pnlAbs = sizeDelta * |price - entryPrice| / entryPrice

            对多头：
                price > entryPrice  => 盈利
                price < entryPrice  => 亏损

            对空头相反。

            中文理解：
            - 价格变动幅度越大，盈亏越大
            - 仓位规模越大，盈亏越大
            - 用 entryPrice 归一化，是把价格变化转成收益率
        */
        if (position.entryPrice == price) return 0;

        uint256 priceDiff = position.entryPrice > price ? position.entryPrice - price : price - position.entryPrice;
        uint256 pnlAbs = sizeDelta * priceDiff / position.entryPrice;

        if (position.isLong) {
            return price >= position.entryPrice ? int256(pnlAbs) : -int256(pnlAbs);
        }
        return price <= position.entryPrice ? int256(pnlAbs) : -int256(pnlAbs);
    }

    function _fundingFee(Position storage position, uint256 sizeDelta) internal view returns (int256) {
        /*
            资金费近似：

                fundingFee = size * (currentFundingRate - entryFundingRate)

            中文理解：
            - 资金费是持仓期间为“多空失衡”支付的成本或获得的补贴
            - 长期偏斜越严重，资金费影响越明显
        */
        int256 currentFundingRate = fundingRateModel.currentRate(position.indexToken);
        int256 fundingDelta = currentFundingRate - position.fundingEntryRate;
        int256 rawFee = int256(sizeDelta) * fundingDelta / int256(PRECISION);

        if (position.isLong) {
            return rawFee;
        }
        return -rawFee;
    }

    function _healthFactor(Position storage position) internal view returns (uint256) {
        /*
            永续仓位健康度近似：

                maintenanceRequirement = size * maintenanceMarginRate
                equity = collateral + pnl - fundingFee
                healthFactor = equity / maintenanceRequirement

            中文解释：
            - equity 是仓位真实可承受损失空间
            - maintenance margin 是维持仓位必须保留的最低安全垫
            - HF < 1 时，系统认为风险过高，可以清算
        */
        MarketConfig storage config = marketConfigs[position.indexToken];
        uint256 maintenanceRequirement = position.size * config.maintenanceMarginBps / BPS;
        if (maintenanceRequirement == 0) return type(uint256).max;

        (uint256 price,) = oracle.getPrice(position.indexToken);
        int256 equity =
            int256(position.collateralAmount) + _calculatePnl(position, price, position.size) - _fundingFee(position, position.size);
        if (equity <= 0) return 0;
        return uint256(equity) * PRECISION / maintenanceRequirement;
    }

    function _updateOpenInterest(address indexToken, uint256 sizeDelta, bool isLong, bool isIncrease) internal {
        if (isLong) {
            longOpenInterest[indexToken] =
                isIncrease ? longOpenInterest[indexToken] + sizeDelta : longOpenInterest[indexToken] - sizeDelta;
        } else {
            shortOpenInterest[indexToken] =
                isIncrease ? shortOpenInterest[indexToken] + sizeDelta : shortOpenInterest[indexToken] - sizeDelta;
        }

        fundingRateModel.updateSkew(indexToken, longOpenInterest[indexToken], shortOpenInterest[indexToken]);
    }

    function _requirePosition(bytes32 positionKey) internal view returns (Position storage position) {
        position = positions[positionKey];
        if (!position.isOpen) revert PositionNotFound();
    }
}
