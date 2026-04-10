// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {ILeverageManager} from "../interfaces/ILeverageManager.sol";
import {ILendingPool} from "../interfaces/ILendingPool.sol";
import {IReyRouter} from "../interfaces/IReyRouter.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {MarginAccount} from "./MarginAccount.sol";
import {PositionManager} from "./PositionManager.sol";

contract LeverageManager is Ownable, ILeverageManager {
    using SafeTransfer for address;

    /*
        杠杆交易本质上不是独立金融原语，而是：

            借贷 + 现货交易

        用户逻辑上是在做：
        1. 自己出一部分保证金
        2. 协议帮他借更多钱
        3. 再把借来的钱换成目标资产
        4. 从而形成放大后的名义敞口

        这个合约是组合调度器：
        - MarginAccount 保证金记账
        - LendingPool 提供借款
        - Router 提供现货兑换
        - PositionManager 记录仓位
    */
    // PRECISION: 杠杆倍数和健康度的统一精度，1e18 代表 1 倍。
    uint256 public constant PRECISION = 1e18;
    // BPS: basis points 分母。
    uint256 public constant BPS = 10_000;
    // MAX_LEVERAGE: 允许的最大杠杆倍数，这里是 10x。
    uint256 public constant MAX_LEVERAGE = 10e18;
    // MIN_HEALTH_FACTOR: 低于这个值的仓位允许被清算。
    uint256 public constant MIN_HEALTH_FACTOR = 11e17;

    // lendingPool: 提供借款资金来源。
    ILendingPool public immutable lendingPool;
    // router: 负责把借来的稳定币换成目标资产。
    IReyRouter public immutable router;
    // oracle: 用于估算仓位价值和健康度。
    IPriceOracle public immutable oracle;
    // marginAccount: 用户保证金账本。
    MarginAccount public immutable marginAccount;
    // positionManager: 记录每个杠杆仓位的元数据。
    PositionManager public immutable positionManager;
    // stableDebtAsset: 默认借入的债务资产，通常是稳定币。
    address public stableDebtAsset;

    event StableDebtAssetUpdated(address indexed stableDebtAsset);
    event PositionOpened(
        uint256 indexed positionId,
        address indexed user,
        address collateralAsset,
        address targetAsset,
        uint256 collateralAmount,
        uint256 borrowedAmount,
        uint256 targetAmount,
        uint256 leverage
    );
    event PositionClosed(
        uint256 indexed positionId,
        address indexed user,
        uint256 returnedCollateral,
        uint256 debtRepaid
    );
    event MarginAdded(uint256 indexed positionId, uint256 amount);
    event PositionLiquidated(uint256 indexed positionId, address indexed liquidator, uint256 debtRepaid, uint256 seizedValue);

    error InvalidLeverage();
    error InvalidPositionOwner();
    error PositionHealthy();
    error UnsupportedRoute();
    error Slippage();
    error Shortfall();

    constructor(
        address initialOwner,
        ILendingPool lendingPool_,
        IReyRouter router_,
        IPriceOracle oracle_,
        MarginAccount marginAccount_,
        PositionManager positionManager_,
        address stableDebtAsset_
    ) Ownable(initialOwner) {
        lendingPool = lendingPool_;
        router = router_;
        oracle = oracle_;
        marginAccount = marginAccount_;
        positionManager = positionManager_;
        stableDebtAsset = stableDebtAsset_;
    }

    /// @notice 更新默认借款资产。
    /// @param stableDebtAsset_ 新的债务资产地址。
    function setStableDebtAsset(address stableDebtAsset_) external onlyOwner {
        stableDebtAsset = stableDebtAsset_;
        emit StableDebtAssetUpdated(stableDebtAsset_);
    }

    /// @notice 开一个基础多头杠杆仓位。
    /// @dev 当前模型是“用户先拿 collateral 做保证金，再借 stableDebtAsset，然后买入 targetAsset”。
    /// @param collateral 用户用来提供保证金的资产。
    /// @param targetAsset 用户最终想持有放大的目标资产。
    /// @param collateralAmount 用户自有保证金数量。
    /// @param leverage 杠杆倍数，1e18=1x，2e18=2x。
    /// @param minTargetAmount 兑换后最少要拿到多少 targetAsset，用于防滑点。
    /// @return positionId 新建仓位编号。
    function openPosition(
        address collateral,
        address targetAsset,
        uint256 collateralAmount,
        uint256 leverage,
        uint256 minTargetAmount
    ) external returns (uint256 positionId) {
        /*
            当前借款量公式：

                borrowedAmount = collateralAmount * (leverage - 1x)

            例如：
            - collateral = 1000
            - leverage = 3x

            则：
                borrowed = 1000 * (3 - 1) = 2000

            最终总名义敞口约为 3000。

            中文流程：
            1. 保证金先转进 MarginAccount
            2. 再从 LendingPool 借出稳定资产
            3. 如有需要，通过 Router 换成目标资产
            4. 最后把这笔组合状态登记到 PositionManager
        */
        if (leverage < PRECISION || leverage > MAX_LEVERAGE) revert InvalidLeverage();

        collateral.safeTransferFrom(msg.sender, address(this), collateralAmount);
        collateral.safeApprove(address(marginAccount), 0);
        collateral.safeApprove(address(marginAccount), collateralAmount);
        marginAccount.depositFor(msg.sender, collateral, collateralAmount);

        uint256 borrowedAmount = collateralAmount * (leverage - PRECISION) / PRECISION;
        lendingPool.borrow(stableDebtAsset, borrowedAmount);

        uint256 targetAmount = borrowedAmount;
        if (targetAsset != stableDebtAsset) {
            targetAmount = _swap(stableDebtAsset, targetAsset, borrowedAmount, minTargetAmount);
        } else if (borrowedAmount < minTargetAmount) {
            revert Slippage();
        }

        positionId = positionManager.createPosition(
            msg.sender,
            collateral,
            stableDebtAsset,
            targetAsset,
            collateralAmount,
            borrowedAmount,
            targetAmount,
            leverage
        );

        emit PositionOpened(positionId, msg.sender, collateral, targetAsset, collateralAmount, borrowedAmount, targetAmount, leverage);
    }

    /// @notice 平掉一个已有杠杆仓位。
    /// @dev 会先把目标资产换回债务资产，再还款，最后释放保证金。
    /// @param positionId 要平掉的仓位编号。
    /// @param minReturnAmount 用户要求最少拿回多少保证金资产，防止执行结果太差。
    function closePosition(uint256 positionId, uint256 minReturnAmount) external {
        PositionManager.Position memory position = positionManager.getPosition(positionId);
        if (position.owner != msg.sender || !position.open) revert InvalidPositionOwner();

        uint256 realizedDebtAsset = position.targetAmount;
        if (position.targetAsset != position.debtAsset) {
            realizedDebtAsset = _swap(position.targetAsset, position.debtAsset, position.targetAmount, position.borrowedAmount);
        }

        uint256 debtToRepay = position.borrowedAmount > realizedDebtAsset ? realizedDebtAsset : position.borrowedAmount;
        position.debtAsset.safeApprove(address(lendingPool), 0);
        position.debtAsset.safeApprove(address(lendingPool), debtToRepay);
        lendingPool.repay(position.debtAsset, debtToRepay);

        if (position.collateralAmount < minReturnAmount) revert Slippage();

        marginAccount.pullToManager(position.owner, position.collateralAsset, position.collateralAmount);
        position.collateralAsset.safeTransfer(position.owner, position.collateralAmount);

        positionManager.reducePosition(positionId, 0, 0, 0);
        positionManager.closePosition(positionId);

        emit PositionClosed(positionId, msg.sender, position.collateralAmount, debtToRepay);
    }

    /// @notice 给现有杠杆仓位追加保证金。
    /// @param positionId 仓位编号。
    /// @param amount 要追加的保证金数量。
    function addMargin(uint256 positionId, uint256 amount) external {
        PositionManager.Position memory position = positionManager.getPosition(positionId);
        if (position.owner != msg.sender || !position.open) revert InvalidPositionOwner();

        position.collateralAsset.safeTransferFrom(msg.sender, address(this), amount);
        position.collateralAsset.safeApprove(address(marginAccount), 0);
        position.collateralAsset.safeApprove(address(marginAccount), amount);
        marginAccount.depositFor(msg.sender, position.collateralAsset, amount);
        positionManager.addMargin(positionId, amount);

        emit MarginAdded(positionId, amount);
    }

    /// @notice 清算一个健康度不足的杠杆仓位。
    /// @dev 当前教学版会把目标资产尽量换回债务资产，还款后没收全部保证金给清算人。
    /// @param positionId 要清算的仓位编号。
    function liquidatePosition(uint256 positionId) external {
        PositionManager.Position memory position = positionManager.getPosition(positionId);
        if (!position.open) revert InvalidPositionOwner();
        if (_positionHealthFactor(position) >= MIN_HEALTH_FACTOR) revert PositionHealthy();

        uint256 realizedDebtAsset = position.targetAmount;
        if (position.targetAsset != position.debtAsset) {
            realizedDebtAsset = _swap(position.targetAsset, position.debtAsset, position.targetAmount, 0);
        }

        uint256 debtToRepay = position.borrowedAmount > realizedDebtAsset ? realizedDebtAsset : position.borrowedAmount;
        position.debtAsset.safeApprove(address(lendingPool), 0);
        position.debtAsset.safeApprove(address(lendingPool), debtToRepay);
        lendingPool.repay(position.debtAsset, debtToRepay);

        uint256 seizedCollateral = position.collateralAmount;
        marginAccount.pullToManager(position.owner, position.collateralAsset, seizedCollateral);
        position.collateralAsset.safeTransfer(msg.sender, seizedCollateral);

        positionManager.reducePosition(positionId, 0, 0, 0);
        positionManager.closePosition(positionId);

        emit PositionLiquidated(positionId, msg.sender, debtToRepay, _assetValue(position.collateralAsset, seizedCollateral));
    }

    /// @notice 查看某个仓位当前的健康度。
    /// @param positionId 仓位编号。
    /// @return 健康度，1e18 代表 1.0。
    function positionHealthFactor(uint256 positionId) external view returns (uint256) {
        PositionManager.Position memory position = positionManager.getPosition(positionId);
        if (!position.open) return type(uint256).max;
        return _positionHealthFactor(position);
    }

    function _positionHealthFactor(PositionManager.Position memory position) internal view returns (uint256) {
        /*
            当前实现里的健康度是教学型简化模型：

                positionHF = collateralValue / debtValue

            中文理解：
            - 保证金价值越高，仓位越安全
            - 借款价值越高，仓位越危险

            真正生产级杠杆系统通常会把：
            - 未实现盈亏
            - 滑点
            - 清算折价
            - 资金费
            一起纳入风险模型。
        */
        uint256 collateralValue = _assetValue(position.collateralAsset, position.collateralAmount);
        uint256 debtValue = _assetValue(position.debtAsset, position.borrowedAmount);
        if (debtValue == 0) return type(uint256).max;
        return collateralValue * PRECISION / debtValue;
    }

    /// @notice 用 Router 做一次单路径兑换。
    /// @param tokenIn 输入资产。
    /// @param tokenOut 输出资产。
    /// @param amountIn 输入数量。
    /// @param minAmountOut 最小可接受输出数量。
    /// @return amountOut 最终拿到的输出数量。
    function _swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut)
        internal
        returns (uint256 amountOut)
    {
        if (tokenIn == tokenOut) return amountIn;

        tokenIn.safeApprove(address(router), 0);
        tokenIn.safeApprove(address(router), amountIn);

        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;

        uint256[] memory amounts =
            router.swapExactTokensForTokens(amountIn, minAmountOut, path, address(this), block.timestamp);
        amountOut = amounts[amounts.length - 1];
        if (amountOut < minAmountOut) revert Slippage();
    }

    /// @notice 把某个资产数量换算成价值。
    /// @param asset 资产地址。
    /// @param amount 数量。
    /// @return 按预言机价格换算后的价值，默认 1e8 价格精度。
    function _assetValue(address asset, uint256 amount) internal view returns (uint256) {
        (uint256 price,) = oracle.getPrice(asset);
        return amount * price / 1e8;
    }
}
