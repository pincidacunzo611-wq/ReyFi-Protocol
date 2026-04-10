// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "../token/ERC20.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";
import {Math} from "../libraries/Math.sol";

interface IFeeRecipientNotifier {
    function notifyFeeReceived(address asset, uint256 amount) external;
}

contract ReyPair is ERC20 {
    using SafeTransfer for address;

    /*
        ReyPair 是 Uniswap V2 风格 AMM 的核心状态机。

        它维护：
        - 两种资产储备
        - LP token
        - 交换逻辑
        - 累计价格

        数学核心是常数积做市：

            x * y = k

        中文理解：
        - 池子里 token0 和 token1 的乘积大致保持恒定
        - 一边被买走越多，另一边价格就越贵
        - 价格不是外部喂出来的，而是由储备比例内生形成

        在当前 CREATE2 版本里，构造参数只保留 token0/token1，
        这样 pair 地址只取决于：
        - Factory 地址
        - token 对
        - Pair 初始化代码

        feeRecipient 改为部署后由 Factory 单独设置，
        避免它进入构造参数后影响 CREATE2 地址稳定性。
    */
    // MINIMUM_LIQUIDITY: 永久锁住的最小 LP，防止池子被完全抽干。
    uint256 public constant MINIMUM_LIQUIDITY = 1000;
    // FEE_BPS: 交易者支付的总手续费，30 bps = 0.3%。
    uint256 public constant FEE_BPS = 30;
    // PROTOCOL_FEE_BPS: 进入协议费接收器的部分，按 amountIn 计算。
    uint256 public constant PROTOCOL_FEE_BPS = 15;
    // BPS: basis points 分母。
    uint256 public constant BPS = 10_000;
    // Q112: TWAP 累计价格使用的定点数精度。
    uint256 internal constant Q112 = 2 ** 112;

    // factory: 创建当前 pair 的工厂地址。
    address public immutable factory;
    // token0/token1: 排序后的交易对资产。
    address public immutable token0;
    address public immutable token1;
    // feeRecipient: 协议手续费接收器，通常会指向 FeeDistributor。
    address public feeRecipient;

    // reserve0/reserve1: 池子记录的储备量，不一定和实时 balance 完全同步。
    uint112 private reserve0;
    uint112 private reserve1;
    // blockTimestampLast: 上次更新储备时的时间戳，用于 TWAP。
    uint32 private blockTimestampLast;

    // priceXCumulativeLast: 累积价格积分，供 TWAPOracle 做时间平均价格。
    uint256 public price0CumulativeLast;
    uint256 public price1CumulativeLast;

    event Mint(address indexed sender, uint256 amount0, uint256 amount1);
    event Burn(address indexed sender, uint256 amount0, uint256 amount1, address indexed to);
    event Swap(
        address indexed sender,
        address indexed tokenIn,
        uint256 amountIn,
        uint256 amountOut,
        address indexed to
    );
    event Sync(uint112 reserve0, uint112 reserve1);
    event FeeRecipientUpdated(address indexed feeRecipient);

    error Forbidden();
    error IdenticalAddresses();
    error InsufficientLiquidity();
    error InsufficientLiquidityMinted();
    error InsufficientLiquidityBurned();
    error InvalidTokenIn();

    constructor(address token0_, address token1_) ERC20("Rey LP Token", "RLP", 18) {
        if (token0_ == token1_) revert IdenticalAddresses();
        factory = msg.sender;
        token0 = token0_;
        token1 = token1_;
        feeRecipient = address(0);
    }

    function getReserves() external view returns (uint112, uint112, uint32) {
        return (reserve0, reserve1, blockTimestampLast);
    }

    function setFeeRecipient(address feeRecipient_) external {
        if (msg.sender != factory) revert Forbidden();
        feeRecipient = feeRecipient_;
        emit FeeRecipientUpdated(feeRecipient_);
    }

    function mint(address to) external returns (uint256 liquidity) {
        /*
            LP 铸造分两种情况：

            1. 初始流动性
               liquidity = sqrt(amount0 * amount1) - MINIMUM_LIQUIDITY

               中文解释：
               - sqrt 是为了让 LP 份额与两边资产乘积的几何平均对应
               - MINIMUM_LIQUIDITY 是防止池子被完全抽干的经典保护措施

            2. 后续加池
               liquidity = min(
                   amount0 * totalSupply / reserve0,
                   amount1 * totalSupply / reserve1
               )

               中文解释：
               - 新 LP 拿到的份额，应该和它对池子贡献的最小比例一致
               - 否则会破坏旧 LP 的权益
        */
        (uint112 _reserve0, uint112 _reserve1,) = this.getReserves();
        uint256 balance0 = _balance(token0);
        uint256 balance1 = _balance(token1);
        uint256 amount0 = balance0 - _reserve0;
        uint256 amount1 = balance1 - _reserve1;

        if (totalSupply == 0) {
            liquidity = Math.sqrt(amount0 * amount1) - MINIMUM_LIQUIDITY;
            _mint(address(0xdead), MINIMUM_LIQUIDITY);
        } else {
            liquidity = Math.min(amount0 * totalSupply / _reserve0, amount1 * totalSupply / _reserve1);
        }
        if (liquidity == 0) revert InsufficientLiquidityMinted();

        _mint(to, liquidity);
        _update(balance0, balance1, _reserve0, _reserve1);
        emit Mint(msg.sender, amount0, amount1);
    }

    function burn(address to) external returns (uint256 amount0, uint256 amount1) {
        (uint112 _reserve0, uint112 _reserve1,) = this.getReserves();
        uint256 balance0 = _balance(token0);
        uint256 balance1 = _balance(token1);
        uint256 liquidity = balanceOf[address(this)];

        amount0 = liquidity * balance0 / totalSupply;
        amount1 = liquidity * balance1 / totalSupply;
        if (amount0 == 0 || amount1 == 0) revert InsufficientLiquidityBurned();

        _burn(address(this), liquidity);
        token0.safeTransfer(to, amount0);
        token1.safeTransfer(to, amount1);
        balance0 = _balance(token0);
        balance1 = _balance(token1);

        _update(balance0, balance1, _reserve0, _reserve1);
        emit Burn(msg.sender, amount0, amount1, to);
    }

    function swap(address tokenIn, uint256 amountIn, address to) external returns (uint256 amountOut) {
        /*
            交换输出公式：

                amountInWithFee = amountIn * (BPS - FEE_BPS)
                amountOut =
                    amountInWithFee * reserveOut
                    / (reserveIn * BPS + amountInWithFee)

            中文理解：
            - 先扣交易手续费
            - 再按常数积模型求能换出多少 tokenOut

            这会自然产生滑点：
            - 交易越大，池子储备被推得越偏
            - 同样的 amountIn，后续拿到的 amountOut 会更少
        */
        (uint112 _reserve0, uint112 _reserve1,) = this.getReserves();
        if (amountIn == 0 || _reserve0 == 0 || _reserve1 == 0) revert InsufficientLiquidity();

        bool zeroForOne = _isZeroForOne(tokenIn);
        amountOut = _computeAmountOut(zeroForOne, amountIn, _reserve0, _reserve1);
        _settleSwap(tokenIn, zeroForOne ? token1 : token0, amountIn, amountOut, to);
        uint256 balance0 = _balance(token0);
        uint256 balance1 = _balance(token1);
        _update(balance0, balance1, _reserve0, _reserve1);

        emit Swap(msg.sender, tokenIn, amountIn, amountOut, to);
    }

    function sync() external {
        _update(_balance(token0), _balance(token1), reserve0, reserve1);
    }

    function quoteOut(address tokenIn, uint256 amountIn) external view returns (uint256 amountOut) {
        if (tokenIn == token0) {
            return _quote(amountIn, reserve0, reserve1);
        }
        if (tokenIn == token1) {
            return _quote(amountIn, reserve1, reserve0);
        }
        revert InvalidTokenIn();
    }

    function _quote(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) internal pure returns (uint256) {
        if (amountIn == 0 || reserveIn == 0 || reserveOut == 0) return 0;
        uint256 amountInWithFee = amountIn * (BPS - FEE_BPS);
        return amountInWithFee * reserveOut / (reserveIn * BPS + amountInWithFee);
    }

    function _isZeroForOne(address tokenIn) internal view returns (bool zeroForOne) {
        if (tokenIn == token0) return true;
        if (tokenIn == token1) return false;
        revert InvalidTokenIn();
    }

    function _computeAmountOut(bool zeroForOne, uint256 amountIn, uint112 _reserve0, uint112 _reserve1)
        internal
        pure
        returns (uint256 amountOut)
    {
        uint256 reserveIn = zeroForOne ? _reserve0 : _reserve1;
        uint256 reserveOut = zeroForOne ? _reserve1 : _reserve0;
        uint256 amountInWithFee = amountIn * (BPS - FEE_BPS);
        amountOut = amountInWithFee * reserveOut / (reserveIn * BPS + amountInWithFee);
        if (amountOut == 0 || amountOut >= reserveOut) revert InsufficientLiquidity();
    }

    function _settleSwap(address tokenIn, address tokenOut, uint256 amountIn, uint256 amountOut, address to) internal {
        tokenOut.safeTransfer(to, amountOut);

        uint256 protocolFee = amountIn * PROTOCOL_FEE_BPS / BPS;
        if (protocolFee != 0 && feeRecipient != address(0)) {
            if (feeRecipient.code.length == 0) {
                tokenIn.safeTransfer(feeRecipient, protocolFee);
                return;
            }

            tokenIn.safeApprove(feeRecipient, 0);
            tokenIn.safeApprove(feeRecipient, protocolFee);
            IFeeRecipientNotifier(feeRecipient).notifyFeeReceived(tokenIn, protocolFee);
        }
    }

    function _update(uint256 balance0, uint256 balance1, uint112 oldReserve0, uint112 oldReserve1) internal {
        /*
            这里除了更新储备，还顺便更新 cumulative price。

            cumulative price 的思想：
            - 每秒都把“当前价格”累计进去
            - 时间越久，累计值越大
            - 两次累计值相减，再除以时间差，就能得到时间平均价格
        */
        uint32 blockTimestamp = uint32(block.timestamp % 2 ** 32);
        uint32 timeElapsed = blockTimestamp - blockTimestampLast;
        if (timeElapsed > 0 && oldReserve0 != 0 && oldReserve1 != 0) {
            price0CumulativeLast += uint256(oldReserve1) * Q112 / oldReserve0 * timeElapsed;
            price1CumulativeLast += uint256(oldReserve0) * Q112 / oldReserve1 * timeElapsed;
        }

        reserve0 = uint112(balance0);
        reserve1 = uint112(balance1);
        blockTimestampLast = blockTimestamp;
        emit Sync(reserve0, reserve1);
    }

    function _balance(address token) internal view returns (uint256) {
        return ERC20(token).balanceOf(address(this));
    }
}
