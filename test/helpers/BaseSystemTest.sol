// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {ERC20} from "../../src/token/ERC20.sol";
import {RTKToken} from "../../src/core/RTKToken.sol";
import {veRTK} from "../../src/core/veRTK.sol";
import {CoreVault} from "../../src/core/CoreVault.sol";
import {FeeDistributor} from "../../src/core/FeeDistributor.sol";
import {RewardController} from "../../src/core/RewardController.sol";
import {PriceOracle} from "../../src/oracle/PriceOracle.sol";
import {TWAPOracle} from "../../src/oracle/TWAPOracle.sol";
import {InterestRateModel} from "../../src/lending/InterestRateModel.sol";
import {LendingPool} from "../../src/lending/LendingPool.sol";
import {RToken} from "../../src/lending/RToken.sol";
import {DebtToken} from "../../src/lending/DebtToken.sol";
import {LiquidationEngine} from "../../src/lending/LiquidationEngine.sol";
import {ReyFactory} from "../../src/dex/ReyFactory.sol";
import {ReyRouter} from "../../src/dex/ReyRouter.sol";
import {ReyPair} from "../../src/dex/ReyPair.sol";
import {MarginAccount} from "../../src/leverage/MarginAccount.sol";
import {PositionManager} from "../../src/leverage/PositionManager.sol";
import {LeverageManager} from "../../src/leverage/LeverageManager.sol";
import {FundingRate} from "../../src/futures/FundingRate.sol";
import {FuturesVault} from "../../src/futures/FuturesVault.sol";
import {PerpetualMarket} from "../../src/futures/PerpetualMarket.sol";
import {FuturesLiquidator} from "../../src/futures/FuturesLiquidator.sol";
import {OptionsPricing} from "../../src/options/OptionsPricing.sol";
import {OptionsVault} from "../../src/options/OptionsVault.sol";
import {OptionsSettlement} from "../../src/options/OptionsSettlement.sol";
import {OptionsMarket} from "../../src/options/OptionsMarket.sol";
import {BondPricing} from "../../src/bonds/BondPricing.sol";
import {BondTreasury} from "../../src/bonds/BondTreasury.sol";
import {BondDepository} from "../../src/bonds/BondDepository.sol";
import {Timelock} from "../../src/governance/Timelock.sol";
import {Governor} from "../../src/governance/Governor.sol";
import {GaugeController} from "../../src/governance/GaugeController.sol";
import {PositionViewer} from "../../src/periphery/PositionViewer.sol";
import {CrossModuleRouter} from "../../src/periphery/CrossModuleRouter.sol";
import {Multicall} from "../../src/periphery/Multicall.sol";

// 测试专用 ERC20。
// 主仓库里的 ERC20 没有外部 mint，这里补一个最小测试壳方便造资金。
contract MockERC20 is ERC20 {
    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_, 18) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

// 治理测试用的目标合约。
// Governor 最后执行的就是它的 setValue。
contract GovernanceTarget {
    uint256 public value;

    function setValue(uint256 newValue) external payable {
        value = newValue;
    }
}

// Multicall 演示壳合约。
// 继承 Multicall，再暴露两个写状态函数，便于验证 delegatecall 批处理效果。
contract MulticallHarness is Multicall {
    uint256 public stored;

    function setStored(uint256 newValue) external returns (uint256) {
        stored = newValue;
        return stored;
    }

    function addStored(uint256 addend) external returns (uint256) {
        stored += addend;
        return stored;
    }
}

// 所有阶段测试共享的基类。
// 作用有三类：
// 1. 部署完整协议环境。
// 2. 提前配好权限、价格、市场参数。
// 3. 提供常用 helper，让每个阶段测试只关注自己的业务流程。
abstract contract BaseSystemTest is Test {
    uint256 internal constant ONE = 1e18;

    // 常用测试参与者。
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal keeper = makeAddr("keeper");
    address internal treasurySink = makeAddr("treasurySink");
    address internal buybackSink = makeAddr("buybackSink");
    address internal vaultSink = makeAddr("vaultSink");
    address internal veSink = makeAddr("veSink");
    address internal gaugeA = makeAddr("gaugeA");
    address internal gaugeB = makeAddr("gaugeB");

    // 三个基础测试资产。
    MockERC20 internal usdc;
    MockERC20 internal weth;
    MockERC20 internal btc;

    // 协议主对象。
    RTKToken internal rtk;
    veRTK internal ve;
    CoreVault internal coreVault;
    FeeDistributor internal feeDistributor;
    RewardController internal rewardController;
    PriceOracle internal priceOracle;
    TWAPOracle internal twapOracle;
    InterestRateModel internal interestRateModel;
    LendingPool internal lendingPool;
    LiquidationEngine internal liquidationEngine;
    ReyFactory internal factory;
    ReyRouter internal router;
    MarginAccount internal marginAccount;
    PositionManager internal positionManager;
    LeverageManager internal leverageManager;
    FundingRate internal fundingRate;
    FuturesVault internal futuresVault;
    PerpetualMarket internal perpetualMarket;
    FuturesLiquidator internal futuresLiquidator;
    OptionsPricing internal optionsPricing;
    OptionsVault internal optionsVault;
    OptionsSettlement internal optionsSettlement;
    OptionsMarket internal optionsMarket;
    BondPricing internal bondPricing;
    BondTreasury internal bondTreasury;
    BondDepository internal bondDepository;
    Timelock internal timelock;
    Governor internal governor;
    GaugeController internal gaugeController;
    PositionViewer internal positionViewer;
    CrossModuleRouter internal crossModuleRouter;
    GovernanceTarget internal governanceTarget;

    function setUp() public virtual {
        // 先部署测试资产。
        usdc = new MockERC20("USD Coin", "USDC");
        weth = new MockERC20("Wrapped Ether", "WETH");
        btc = new MockERC20("Wrapped Bitcoin", "WBTC");

        // 核心层。
        rtk = new RTKToken(address(this), block.timestamp);
        ve = new veRTK(address(this), rtk);
        coreVault = new CoreVault(address(this));
        feeDistributor = new FeeDistributor(address(this), vaultSink, veSink, treasurySink, buybackSink);
        rewardController = new RewardController(address(this), rtk);

        // 价格和利率层。
        priceOracle = new PriceOracle(address(this));
        twapOracle = new TWAPOracle(address(this));
        interestRateModel = new InterestRateModel(address(this), 5e16, 2e17, 8e17, 8e17);

        // 借贷和 DEX 层。
        lendingPool = new LendingPool(address(this), priceOracle, interestRateModel, ve);
        liquidationEngine = new LiquidationEngine(address(this), lendingPool);
        factory = new ReyFactory(address(this), address(feeDistributor));
        router = new ReyRouter(factory);

        // 杠杆层。
        marginAccount = new MarginAccount(address(this));
        positionManager = new PositionManager(address(this));
        leverageManager = new LeverageManager(
            address(this), lendingPool, router, priceOracle, marginAccount, positionManager, address(usdc)
        );

        // 永续层。
        fundingRate = new FundingRate(address(this));
        futuresVault = new FuturesVault(address(this), coreVault);
        perpetualMarket = new PerpetualMarket(address(this), priceOracle, fundingRate, futuresVault, feeDistributor);
        futuresLiquidator = new FuturesLiquidator(address(this), perpetualMarket);

        // 期权层。
        optionsPricing = new OptionsPricing(address(this), 8000, 12_000);
        optionsVault = new OptionsVault(address(this), coreVault);
        optionsSettlement = new OptionsSettlement(address(this), priceOracle);
        optionsMarket = new OptionsMarket(
            address(this), priceOracle, optionsPricing, optionsVault, optionsSettlement, feeDistributor
        );

        // 债券层。
        bondPricing = new BondPricing(address(this));
        bondTreasury = new BondTreasury(address(this));
        bondDepository = new BondDepository(address(this), rtk, priceOracle, bondPricing, bondTreasury);

        // 治理层。
        timelock = new Timelock(address(this), 2 days);
        governor = new Governor(address(this), address(ve), timelock);
        gaugeController = new GaugeController(address(this), address(ve), address(rewardController));

        // GaugeController 在 checkpoint 时会调用 RewardController.configureGauge。
        // 所以需要把 RewardController 的 owner 转给 GaugeController。
        rewardController.transferOwnership(address(gaugeController));

        // 外围工具层。
        positionViewer = new PositionViewer(positionManager, perpetualMarket, optionsMarket, lendingPool);
        crossModuleRouter = new CrossModuleRouter(
            coreVault, lendingPool, leverageManager, perpetualMarket, optionsMarket, router, ve, rtk
        );
        governanceTarget = new GovernanceTarget();

        // RTK 的增发权限只给需要发币的模块。
        rtk.setMinter(address(this), true);
        rtk.setMinter(address(rewardController), true);
        rtk.setMinter(address(bondDepository), true);

        // 允许 LeverageManager 更新保证金和仓位账本。
        marginAccount.setManager(address(leverageManager), true);
        positionManager.setManager(address(leverageManager), true);

        // 下游权限统一配置。
        fundingRate.setAuthorizedMarket(address(perpetualMarket), true);
        fundingRate.setFundingConfig(address(weth), 2e17, 2e17);
        fundingRate.setFundingConfig(address(btc), 2e17, 2e17);
        futuresVault.setAuthorizedMarket(address(perpetualMarket), true);
        optionsVault.setAuthorizedMarket(address(optionsMarket), true);
        optionsSettlement.setAuthorizedMarket(address(optionsMarket), true);
        bondTreasury.setDepository(address(bondDepository), true);
        timelock.setProposer(address(governor), true);
        timelock.setExecutor(address(governor), true);

        // 录入价格，精度 1e8。
        _supportAsset(address(usdc), 1e8);
        _supportAsset(address(weth), 2_000e8);
        _supportAsset(address(btc), 30_000e8);
        _supportAsset(address(rtk), 2e8);

        // 打开 Vault 资产和模块权限。
        coreVault.setSupportedAsset(address(usdc), true);
        coreVault.setSupportedAsset(address(weth), true);
        coreVault.setSupportedAsset(address(btc), true);
        coreVault.setSupportedAsset(address(rtk), true);
        coreVault.setModule(address(optionsVault), address(usdc), true);
        coreVault.setModule(address(futuresVault), address(usdc), true);

        // 上线借贷市场。
        _listMarket(address(usdc), 8_500, 500);
        _listMarket(address(weth), 8_000, 700);
        _listMarket(address(btc), 7_500, 900);

        // 给各参与者铸初始资产。
        _mintFor(address(this), 10_000_000 * ONE);
        _mintFor(alice, 1_000_000 * ONE);
        _mintFor(bob, 1_000_000 * ONE);
        _mintFor(carol, 1_000_000 * ONE);
        _mintFor(keeper, 1_000_000 * ONE);

        // 给永续、期权和 Vault 系统准备基础流动性。
        _seedVaultLiquidity();
    }

    function _mintFor(address user, uint256 amount) internal {
        usdc.mint(user, amount);
        weth.mint(user, amount);
        btc.mint(user, amount);
        rtk.mint(user, amount);
    }

    function _supportAsset(address asset, uint256 price) internal {
        priceOracle.setSupportedAsset(asset, true);
        priceOracle.setPrice(asset, price);
    }

    // 统一创建借贷市场，避免每个测试重复写 listing 参数。
    function _listMarket(address asset, uint256 collateralFactorBps, uint256 liquidationBonusBps) internal {
        lendingPool.listMarket(
            LendingPool.MarketListingParams({
                asset: asset,
                collateralFactorBps: collateralFactorBps,
                liquidationBonusBps: liquidationBonusBps,
                supplyCap: 0,
                borrowCap: 0,
                rTokenName: string.concat("R-", ERC20(asset).symbol()),
                rTokenSymbol: string.concat("r", ERC20(asset).symbol()),
                debtTokenName: string.concat("D-", ERC20(asset).symbol()),
                debtTokenSymbol: string.concat("d", ERC20(asset).symbol())
            })
        );
    }

    // 统一给 vault 体系准备初始流动性。
    function _seedVaultLiquidity() internal {
        _approveAll(address(this));
        futuresVault.depositLiquidity(address(usdc), 500_000 * ONE);
        optionsVault.depositLiquidity(address(usdc), 500_000 * ONE);
        coreVault.deposit(address(usdc), 100_000 * ONE);
    }

    // 给常用协议入口开无限授权。
    // 这样测试主体可以专心看业务步骤，不会被 approve 噪音淹没。
    function _approveAll(address user) internal {
        vm.startPrank(user);
        usdc.approve(address(coreVault), type(uint256).max);
        usdc.approve(address(lendingPool), type(uint256).max);
        usdc.approve(address(router), type(uint256).max);
        usdc.approve(address(leverageManager), type(uint256).max);
        usdc.approve(address(optionsMarket), type(uint256).max);
        usdc.approve(address(feeDistributor), type(uint256).max);
        usdc.approve(address(liquidationEngine), type(uint256).max);
        usdc.approve(address(futuresVault), type(uint256).max);
        usdc.approve(address(optionsVault), type(uint256).max);
        usdc.approve(address(bondDepository), type(uint256).max);
        usdc.approve(address(crossModuleRouter), type(uint256).max);
        usdc.approve(address(perpetualMarket), type(uint256).max);

        weth.approve(address(coreVault), type(uint256).max);
        weth.approve(address(lendingPool), type(uint256).max);
        weth.approve(address(router), type(uint256).max);
        weth.approve(address(leverageManager), type(uint256).max);
        weth.approve(address(perpetualMarket), type(uint256).max);
        weth.approve(address(crossModuleRouter), type(uint256).max);

        btc.approve(address(coreVault), type(uint256).max);
        btc.approve(address(lendingPool), type(uint256).max);
        btc.approve(address(router), type(uint256).max);
        btc.approve(address(leverageManager), type(uint256).max);
        btc.approve(address(crossModuleRouter), type(uint256).max);

        rtk.approve(address(ve), type(uint256).max);
        rtk.approve(address(crossModuleRouter), type(uint256).max);
        vm.stopPrank();
    }

    // 建一个现货池，给后面的 swap、TWAP、LP staking 测试复用。
    function _seedDexPair(address tokenA, address tokenB, uint256 amountA, uint256 amountB, address provider)
        internal
        returns (ReyPair pair)
    {
        _approveAll(provider);
        vm.prank(provider);
        router.addLiquidity(tokenA, tokenB, amountA, amountB, 0, 0, provider, block.timestamp);
        pair = ReyPair(factory.pairFor(tokenA, tokenB));
    }

    function _supply(address user, address asset, uint256 amount) internal {
        _approveAll(user);
        vm.prank(user);
        lendingPool.supply(asset, amount);
    }

    function _borrow(address user, address asset, uint256 amount) internal {
        vm.prank(user);
        lendingPool.borrow(asset, amount);
    }

    // 把 LendingPool.market 里最常用的 rToken 和 debtToken 抽出来，便于断言。
    function _marketTokens(address asset) internal view returns (RToken rToken, DebtToken debtToken) {
        (bool okR, bytes memory rawR) = address(lendingPool).staticcall(abi.encodeWithSignature("markets(address)", asset));
        require(okR, "market lookup failed");
        (, address rTokenAddr, address debtTokenAddr,,,,,,) = abi.decode(
            rawR,
            (bool, address, address, uint256, uint256, uint256, uint256, uint256, uint256)
        );
        rToken = RToken(rTokenAddr);
        debtToken = DebtToken(debtTokenAddr);
    }
}