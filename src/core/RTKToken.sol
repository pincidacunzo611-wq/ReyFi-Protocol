// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {ERC20} from "../token/ERC20.sol";
import {IRTKToken} from "../interfaces/IRTKToken.sol";

contract RTKToken is ERC20, Ownable, IRTKToken {
    /*
        RTK 是协议层的主代币，它承担三类职责：

        1. 激励媒介
           RewardController 按周排放 RTK 给各个 gauge。

        2. 协议资产负债工具
           BondDepository 会在债券赎回时 mint RTK 给用户。

        3. 价值捕获终点
           协议其他模块的手续费、回购和治理最终都会影响 RTK 的供需。

        这个合约当前实现的是“受控增发模型”：

        - 不是任何人都能 mint
        - 必须通过 minter 白名单
        - 总供应量不能超过 MAX_SUPPLY

        这样做的核心目的，是把 RTK 从“普通 ERC20”变成“协议发行权受控的经济单元”。
    */
    // MAX_SUPPLY: RTK 的理论总上限，所有 mint 总和不能超过这里。
    uint256 public constant override MAX_SUPPLY = 100_000_000 ether;
    // YEAR_X_EMISSION: 每个阶段的“每周排放量”，RewardController 会按这个值分发。
    uint256 public constant YEAR_1_EMISSION = 264_000 ether;
    uint256 public constant YEAR_2_EMISSION = 198_000 ether;
    uint256 public constant YEAR_3_EMISSION = 148_500 ether;
    uint256 public constant YEAR_4_EMISSION = 111_375 ether;
    // EMISSION_EPOCH: emission 的时间步长，这里按 7 天为一个 epoch。
    uint256 public constant EMISSION_EPOCH = 7 days;

    // emissionStart: 排放曲线起点时间，用来判断现在处于第几个排放阶段。
    uint256 public immutable emissionStart;
    // minters: 允许增发 RTK 的白名单地址。
    mapping(address => bool) public minters;

    event MinterUpdated(address indexed minter, bool enabled);

    error NotMinter();
    error MaxSupplyExceeded();

    /// @notice 初始化 RTK 基础参数和排放起点。
    /// @param initialOwner owner 地址。
    /// @param emissionStart_ 排放曲线起始时间。
    constructor(address initialOwner, uint256 emissionStart_) ERC20("REY TOKEN", "RTK", 18) Ownable(initialOwner) {
        emissionStart = emissionStart_;
    }

    modifier onlyMinter() {
        if (!minters[msg.sender]) revert NotMinter();
        _;
    }

    function mint(address to, uint256 amount) external onlyMinter {
        if (totalSupply + amount > MAX_SUPPLY) revert MaxSupplyExceeded();
        _mint(to, amount);
    }

    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }

    function setMinter(address minter, bool enabled) external onlyOwner {
        minters[minter] = enabled;
        emit MinterUpdated(minter, enabled);
    }

    function epochEmission() external view returns (uint256) {
        /*
            这里实现的是一个按年份分段递减的排放曲线。

            中文理解：
            - 第一年排放最高，用来冷启动生态
            - 后面每年逐步递减，降低通胀压力

            数学上它不是连续函数，而是一个分段常数函数：

                emission(week) =
                    YEAR_1_EMISSION, week in [0, 52)
                    YEAR_2_EMISSION, week in [52, 104)
                    YEAR_3_EMISSION, week in [104, 156)
                    YEAR_4_EMISSION, week >= 156

            这种设计的优点是：
            - 链上实现简单
            - 治理和测试都容易验证
            - 对协议经济学来说已经足够表达“递减排放”
        */
        if (block.timestamp < emissionStart) return YEAR_1_EMISSION;
        uint256 weekIndex = (block.timestamp - emissionStart) / EMISSION_EPOCH;
        if (weekIndex < 52) return YEAR_1_EMISSION;
        if (weekIndex < 104) return YEAR_2_EMISSION;
        if (weekIndex < 156) return YEAR_3_EMISSION;
        return YEAR_4_EMISSION;
    }
}
