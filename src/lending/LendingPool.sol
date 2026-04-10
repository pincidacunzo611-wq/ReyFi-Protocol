// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {ILendingPool} from "../interfaces/ILendingPool.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {IInterestRateModel} from "../interfaces/IInterestRateModel.sol";
import {IveRTK} from "../interfaces/IveRTK.sol";
import {RToken} from "./RToken.sol";
import {DebtToken} from "./DebtToken.sol";

contract LendingPool is Ownable, ILendingPool {
    using SafeTransfer for address;

    /*
        LendingPool 是借贷系统的主账本。

        它维护三类信息：
        1. 每个资产市场的配置
        2. 每个用户的供给仓位
        3. 每个用户的债务仓位

        这个合约最核心的任务，不是“转账”，而是：
        - 计算抵押价值
        - 计算债务价值
        - 判断借款是否安全
        - 在不安全时允许清算
    */
    uint256 public constant PRECISION = 1e18;
    uint256 public constant BPS = 10_000;
    uint256 public constant MAX_DISCOUNT_BPS = 3_000;
    uint256 public constant LIQUIDATION_THRESHOLD_BPS = 10_000;

    /*
        Market 表示某个资产市场的全局配置和总账。
        isListed: 这个资产是否已上线借贷市场。
        rToken: 存款凭证地址。
        debtToken: 借款凭证地址。
        totalSupplyAssets: 全市场累计存入的底层资产数量。
        totalBorrowAssets: 全市场累计借出的底层资产数量。
        collateralFactorBps: 抵押折扣率，决定该资产能提供多少抵押价值。
        liquidationBonusBps: 清算奖励比例。
        supplyCap: 存款上限，0 表示不限。
        borrowCap: 借款上限，0 表示不限。
    */
    struct Market {
        bool isListed;
        address rToken;
        address debtToken;
        uint256 totalSupplyAssets;
        uint256 totalBorrowAssets;
        uint256 collateralFactorBps;
        uint256 liquidationBonusBps;
        uint256 supplyCap;
        uint256 borrowCap;
    }

    /*
        MarketListingParams 是上线新市场时的一次性配置包。
        这样做除了更清晰，也能减少外部函数入参数量，避免 stack too deep。
    */
    struct MarketListingParams {
        address asset;
        uint256 collateralFactorBps;
        uint256 liquidationBonusBps;
        uint256 supplyCap;
        uint256 borrowCap;
        string rTokenName;
        string rTokenSymbol;
        string debtTokenName;
        string debtTokenSymbol;
    }

    // oracle: 价格源，所有抵押价值/债务价值都依赖这里。
    IPriceOracle public immutable oracle;
    // interestRateModel: 利率模型，按利用率算借款利率。
    IInterestRateModel public interestRateModel;
    // veToken: 用于给长期参与者提供借款折扣的 veRTK 合约。
    IveRTK public veToken;
    // listedAssets: 当前已经上架的所有市场资产，便于遍历计算总抵押/总债务。
    address[] public listedAssets;

    // markets: 资产 => 市场配置与总账。
    mapping(address => Market) public markets;
    // supplied: 用户在某个资产市场里存了多少底层资产。
    mapping(address => mapping(address => uint256)) public supplied;
    // borrowed: 用户在某个资产市场里借了多少底层资产。
    mapping(address => mapping(address => uint256)) public borrowed;

    event MarketListed(
        address indexed asset,
        address rToken,
        address debtToken,
        uint256 collateralFactorBps,
        uint256 liquidationBonusBps,
        uint256 supplyCap,
        uint256 borrowCap
    );
    event MarketConfigUpdated(
        address indexed asset,
        uint256 collateralFactorBps,
        uint256 liquidationBonusBps,
        uint256 supplyCap,
        uint256 borrowCap
    );
    event InterestRateModelUpdated(address indexed model);
    event veTokenUpdated(address indexed veToken);
    event Supplied(address indexed user, address indexed asset, uint256 amount);
    event Borrowed(address indexed user, address indexed asset, uint256 amount);
    event Repaid(address indexed payer, address indexed user, address indexed asset, uint256 amount);
    event Liquidated(
        address indexed liquidator,
        address indexed borrower,
        address indexed collateralAsset,
        address debtAsset,
        uint256 repaidAmount,
        uint256 seizedCollateral
    );

    error MarketNotListed();
    error MarketAlreadyListed();
    error SupplyCapExceeded();
    error BorrowCapExceeded();
    error InsufficientLiquidity();
    error InsufficientCollateral();
    error HealthyPosition();
    error InvalidConfiguration();
    error ZeroAmount();

    constructor(address initialOwner, IPriceOracle oracle_, IInterestRateModel interestRateModel_, IveRTK veToken_)
        Ownable(initialOwner)
    {
        oracle = oracle_;
        interestRateModel = interestRateModel_;
        veToken = veToken_;
    }

    /// @notice 上线一个新的借贷市场。
    /// @param params 市场创建参数打包结构。
    /// @return rToken 新市场的存款凭证地址。
    /// @return debtToken 新市场的债务凭证地址。
    function listMarket(MarketListingParams calldata params) external onlyOwner returns (address rToken, address debtToken) {
        if (markets[params.asset].isListed) revert MarketAlreadyListed();
        if (
            params.collateralFactorBps == 0 || params.collateralFactorBps > BPS
                || params.liquidationBonusBps >= BPS
        ) {
            revert InvalidConfiguration();
        }

        (rToken, debtToken) =
            _deployMarketTokens(
                params.asset,
                params.rTokenName,
                params.rTokenSymbol,
                params.debtTokenName,
                params.debtTokenSymbol
            );
        _initializeMarket(
            params.asset,
            rToken,
            debtToken,
            params.collateralFactorBps,
            params.liquidationBonusBps,
            params.supplyCap,
            params.borrowCap
        );
        listedAssets.push(params.asset);

        emit MarketListed(
            params.asset,
            rToken,
            debtToken,
            params.collateralFactorBps,
            params.liquidationBonusBps,
            params.supplyCap,
            params.borrowCap
        );
    }

    /// @notice 修改某个借贷市场的风控参数。
    /// @param asset 要修改的底层资产。
    /// @param collateralFactorBps 抵押系数。
    /// @param liquidationBonusBps 清算奖励。
    /// @param supplyCap 存款上限。
    /// @param borrowCap 借款上限。
    function setMarketConfig(
        address asset,
        uint256 collateralFactorBps,
        uint256 liquidationBonusBps,
        uint256 supplyCap,
        uint256 borrowCap
    ) external onlyOwner {
        Market storage market = _requireMarket(asset);
        if (collateralFactorBps == 0 || collateralFactorBps > BPS || liquidationBonusBps >= BPS) {
            revert InvalidConfiguration();
        }

        market.collateralFactorBps = collateralFactorBps;
        market.liquidationBonusBps = liquidationBonusBps;
        market.supplyCap = supplyCap;
        market.borrowCap = borrowCap;

        emit MarketConfigUpdated(asset, collateralFactorBps, liquidationBonusBps, supplyCap, borrowCap);
    }

    /// @notice 更换利率模型。
    /// @param interestRateModel_ 新的利率模型地址。
    function setInterestRateModel(IInterestRateModel interestRateModel_) external onlyOwner {
        interestRateModel = interestRateModel_;
        emit InterestRateModelUpdated(address(interestRateModel_));
    }

    /// @notice 更换 ve 折扣来源。
    /// @param veToken_ 新的 veRTK 合约地址。
    function setVeToken(IveRTK veToken_) external onlyOwner {
        veToken = veToken_;
        emit veTokenUpdated(address(veToken_));
    }

    /// @notice 向某个市场存入底层资产。
    /// @param asset 要存入的资产。
    /// @param amount 存入数量。
    function supply(address asset, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        Market storage market = _requireMarket(asset);
        uint256 newTotalSupply = market.totalSupplyAssets + amount;
        if (market.supplyCap != 0 && newTotalSupply > market.supplyCap) revert SupplyCapExceeded();

        market.totalSupplyAssets = newTotalSupply;
        supplied[msg.sender][asset] += amount;

        asset.safeTransferFrom(msg.sender, address(this), amount);
        RToken(market.rToken).mint(msg.sender, amount);

        emit Supplied(msg.sender, asset, amount);
    }

    /// @notice 从某个市场借出资产。
    /// @param asset 要借出的资产。
    /// @param amount 借出数量。
    function borrow(address asset, uint256 amount) external {
        /*
            借款前最重要的检查是：

                borrowValueAfter <= collateralValue

            中文理解：
            - 用户不是只要有抵押物就能借
            - 而是借完之后，全部债务的价值仍然要被折扣后的抵押价值覆盖

            这里的抵押价值不是按 100% 计，而是：

                collateralValue =
                    Σ(amount_i * price_i * collateralFactor_i)

            debtValue =
                    Σ(debt_i * price_i)
        */
        if (amount == 0) revert ZeroAmount();
        Market storage market = _requireMarket(asset);
        uint256 availableCash = _availableCash(asset, market);
        if (availableCash < amount) revert InsufficientLiquidity();

        uint256 newTotalBorrow = market.totalBorrowAssets + amount;
        if (market.borrowCap != 0 && newTotalBorrow > market.borrowCap) revert BorrowCapExceeded();

        borrowed[msg.sender][asset] += amount;
        market.totalBorrowAssets = newTotalBorrow;

        if (_borrowValue(msg.sender) > _collateralValue(msg.sender)) {
            borrowed[msg.sender][asset] -= amount;
            market.totalBorrowAssets -= amount;
            revert InsufficientCollateral();
        }

        DebtToken(market.debtToken).mint(msg.sender, amount);
        asset.safeTransfer(msg.sender, amount);

        emit Borrowed(msg.sender, asset, amount);
    }

    /// @notice 偿还自己的债务。
    /// @param asset 要归还的债务资产。
    /// @param amount 偿还数量。
    function repay(address asset, uint256 amount) external {
        _repay(asset, msg.sender, msg.sender, amount);
    }

    /// @notice 替别人还款。
    /// @param asset 要归还的债务资产。
    /// @param borrower 被还款的借款人。
    /// @param amount 偿还数量。
    function repayFor(address asset, address borrower, uint256 amount) external {
        _repay(asset, borrower, msg.sender, amount);
    }

    /// @notice 清算一个健康度不足的借贷账户。
    /// @param borrower 被清算人。
    /// @param collateral 要没收的抵押资产。
    /// @param debt 要代还的债务资产。
    /// @param amount 清算人愿意偿还的数量。
    function liquidate(address borrower, address collateral, address debt, uint256 amount) external {
        if (healthFactor(borrower) >= PRECISION) revert HealthyPosition();

        Market storage collateralMarket = _requireMarket(collateral);
        _requireMarket(debt);

        uint256 userDebt = borrowed[borrower][debt];
        uint256 repayAmount = amount > userDebt ? userDebt : amount;
        _repay(debt, borrower, msg.sender, repayAmount);

        uint256 debtValue = _assetValue(debt, repayAmount);
        uint256 seizeValue = debtValue * (BPS + collateralMarket.liquidationBonusBps) / BPS;
        uint256 seizeAmount = _assetAmountFromValue(collateral, seizeValue);

        uint256 userCollateral = supplied[borrower][collateral];
        if (seizeAmount > userCollateral) seizeAmount = userCollateral;

        supplied[borrower][collateral] -= seizeAmount;
        collateralMarket.totalSupplyAssets -= seizeAmount;
        RToken(collateralMarket.rToken).burn(borrower, seizeAmount);
        collateral.safeTransfer(msg.sender, seizeAmount);

        emit Liquidated(msg.sender, borrower, collateral, debt, repayAmount, seizeAmount);
    }

    /// @notice 查看某个借贷账户当前健康度。
    /// @param user 用户地址。
    /// @return 健康度，1e18 代表 1.0。
    function healthFactor(address user) public view returns (uint256) {
        /*
            健康因子：

                healthFactor = adjustedCollateral / debtValue

            当前实现里 adjustedCollateral 近似就是折扣后抵押价值。

            中文解释：
            - > 1：系统认为仓位还安全
            - < 1：抵押价值不足，可以被清算

            这是借贷风险控制里最关键的单一指标。
        */
        uint256 debtValue = _borrowValue(user);
        if (debtValue == 0) return type(uint256).max;

        uint256 adjustedCollateral = _collateralValue(user) * LIQUIDATION_THRESHOLD_BPS / BPS;
        return adjustedCollateral * PRECISION / debtValue;
    }

    /// @notice 读取某个用户在某个市场的“有效借款利率”。
    /// @dev 先按利用率算基础利率，再叠加 veRTK 折扣。
    /// @param user 用户地址。
    /// @param asset 借款资产。
    /// @return 最终借款利率。
    function effectiveBorrowRate(address user, address asset) external view returns (uint256) {
        /*
            这是“借贷层”和“veRTK 飞轮”的连接点。

            逻辑：
            1. 先根据池子利用率算基础借款利率
            2. 再根据用户的 ve boost 给折扣

            中文理解：
            - 锁仓时间越长、ve 权重越高
            - 借款成本越低

            这会鼓励真正长期使用协议的用户锁仓 RTK。
        */
        Market storage market = _requireMarket(asset);
        uint256 rate = interestRateModel.borrowRate(
            _availableCash(asset, market),
            market.totalBorrowAssets
        );

        if (address(veToken) == address(0)) return rate;

        uint256 boost = veToken.boostFactor(user);
        if (boost <= PRECISION) return rate;

        uint256 extraBoost = boost - PRECISION;
        uint256 maxExtraBoost = 15e17;
        if (extraBoost > maxExtraBoost) extraBoost = maxExtraBoost;

        uint256 discountBps = extraBoost * MAX_DISCOUNT_BPS / maxExtraBoost;
        if (discountBps > MAX_DISCOUNT_BPS) discountBps = MAX_DISCOUNT_BPS;
        return rate * (BPS - discountBps) / BPS;
    }

    /// @notice 返回已上线市场数量。
    function marketCount() external view returns (uint256) {
        return listedAssets.length;
    }

    /// @notice 查看某个市场当前还能借出的空闲流动性。
    /// @param asset 市场资产。
    /// @return 当前可用流动性。
    function availableLiquidity(address asset) external view returns (uint256) {
        return _availableCash(asset, _requireMarket(asset));
    }

    /// @notice 计算某个用户的总抵押价值。
    /// @param user 用户地址。
    /// @return 总抵押价值。
    function collateralValue(address user) external view returns (uint256) {
        return _collateralValue(user);
    }

    /// @notice 计算某个用户的总债务价值。
    /// @param user 用户地址。
    /// @return 总债务价值。
    function borrowValue(address user) external view returns (uint256) {
        return _borrowValue(user);
    }

    function _repay(address asset, address borrower, address payer, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        Market storage market = _requireMarket(asset);
        uint256 debtBalance = borrowed[borrower][asset];
        uint256 repayAmount = amount > debtBalance ? debtBalance : amount;

        borrowed[borrower][asset] = debtBalance - repayAmount;
        market.totalBorrowAssets -= repayAmount;

        asset.safeTransferFrom(payer, address(this), repayAmount);
        DebtToken(market.debtToken).burn(borrower, repayAmount);

        emit Repaid(payer, borrower, asset, repayAmount);
    }

    function _collateralValue(address user) internal view returns (uint256 totalValue) {
        uint256 length = listedAssets.length;
        for (uint256 i = 0; i < length; ++i) {
            address asset = listedAssets[i];
            uint256 amount = supplied[user][asset];
            if (amount == 0) continue;

            Market storage market = markets[asset];
            uint256 value = _assetValue(asset, amount);
            totalValue += value * market.collateralFactorBps / BPS;
        }
    }

    function _borrowValue(address user) internal view returns (uint256 totalValue) {
        uint256 length = listedAssets.length;
        for (uint256 i = 0; i < length; ++i) {
            address asset = listedAssets[i];
            uint256 amount = borrowed[user][asset];
            if (amount == 0) continue;
            totalValue += _assetValue(asset, amount);
        }
    }

    function _assetValue(address asset, uint256 amount) internal view returns (uint256) {
        (uint256 price,) = oracle.getPrice(asset);
        return amount * price / 1e8;
    }

    function _assetAmountFromValue(address asset, uint256 value) internal view returns (uint256) {
        (uint256 price,) = oracle.getPrice(asset);
        return value * 1e8 / price;
    }

    function _availableCash(address asset, Market storage market) internal view returns (uint256) {
        market;
        return _tokenBalance(asset);
    }

    function _tokenBalance(address asset) internal view returns (uint256) {
        return IERC20Like(asset).balanceOf(address(this));
    }

    function _deployMarketTokens(
        address asset,
        string calldata rTokenName,
        string calldata rTokenSymbol,
        string calldata debtTokenName,
        string calldata debtTokenSymbol
    ) internal returns (address rToken, address debtToken) {
        rToken = address(new RToken(address(this), asset, rTokenName, rTokenSymbol));
        debtToken = address(new DebtToken(address(this), asset, debtTokenName, debtTokenSymbol));
    }

    function _initializeMarket(
        address asset,
        address rToken,
        address debtToken,
        uint256 collateralFactorBps,
        uint256 liquidationBonusBps,
        uint256 supplyCap,
        uint256 borrowCap
    ) internal {
        Market storage market = markets[asset];
        market.isListed = true;
        market.rToken = rToken;
        market.debtToken = debtToken;
        market.collateralFactorBps = collateralFactorBps;
        market.liquidationBonusBps = liquidationBonusBps;
        market.supplyCap = supplyCap;
        market.borrowCap = borrowCap;
    }

    function _requireMarket(address asset) internal view returns (Market storage market) {
        market = markets[asset];
        if (!market.isListed) revert MarketNotListed();
    }
}

interface IERC20Like {
    function balanceOf(address account) external view returns (uint256);
}
