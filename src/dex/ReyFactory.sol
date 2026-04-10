// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {ReyPair} from "./ReyPair.sol";
import {IReyFactory} from "../interfaces/IReyFactory.sol";

contract ReyFactory is Ownable, IReyFactory {
    /*
        Factory 是 DEX 的注册中心。

        它自己不做 AMM 数学，也不持有交易对储备。
        它负责两件事：

        1. 创建新的 Pair
        2. 按 token 对推导出 Pair 地址

        现在这个合约改成了 CREATE2 部署模式。

        中文理解：
        - Pair 地址不再主要依赖存储映射
        - 而是由 factory 地址、salt、pair 初始化代码哈希共同决定
        - 只要 token 对相同，理论上 pair 地址就是可预测的

        CREATE2 地址公式：

            pair =
                address(
                    uint160(
                        uint256(
                            keccak256(
                                0xff ++ factory ++ salt ++ initCodeHash
                            )
                        )
                    )
                )

        其中：
        - salt = keccak256(token0, token1)
        - initCodeHash = keccak256(creationCode ++ constructorArgs)

        这样做的好处：
        - 前端和链上模块都可以不查存储，直接算出 pair 地址
        - 路由和外围模块更容易做纯函数式地址推导
    */
    // feeRecipient: 新创建 pair 的协议费接收器。
    address public feeRecipient;
    // allPairs: 当前工厂创建过的全部 pair 地址。
    address[] public allPairs;

    event PairCreated(address indexed token0, address indexed token1, address pair, uint256 pairCount);
    event FeeRecipientUpdated(address indexed feeRecipient);

    error IdenticalAddresses();
    error FactoryZeroAddress();
    error PairExists();

    constructor(address initialOwner, address feeRecipient_) Ownable(initialOwner) {
        feeRecipient = feeRecipient_;
    }

    /// @notice 返回某两个 token 对应的 pair 地址。
    /// @dev 当前实现里 getPair 只是对 pairFor 的兼容封装，主语义是“计算地址”而不是“查存储”。
    /// @param tokenA 交易对中的第一个 token。
    /// @param tokenB 交易对中的第二个 token。
    /// @return pair 这两个 token 对应的理论 pair 地址。
    function getPair(address tokenA, address tokenB) external view returns (address pair) {
        return pairFor(tokenA, tokenB);
    }

    /// @notice 用 CREATE2 公式预测两个 token 的 pair 地址。
    /// @dev 只要 token 对、factory 地址和 Pair creationCode 不变，结果就唯一确定。
    /// @param tokenA 交易对中的第一个 token。
    /// @param tokenB 交易对中的第二个 token。
    /// @return pair 预测得到的 pair 地址；如果输入无效则返回 address(0)。
    function pairFor(address tokenA, address tokenB) public view returns (address pair) {
        if (tokenA == tokenB) return address(0);
        (address token0, address token1) = _sortTokens(tokenA, tokenB);
        if (token0 == address(0)) return address(0);

        bytes32 salt = keccak256(abi.encodePacked(token0, token1));
        bytes32 initCodeHash = keccak256(abi.encodePacked(type(ReyPair).creationCode, abi.encode(token0, token1)));
        bytes32 hash = keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, initCodeHash));
        return address(uint160(uint256(hash)));
    }

    /// @notice 创建一个新的交易对合约。
    /// @dev 内部会先排序 token，再检查 pair 地址是否已经有代码，最后用 CREATE2 部署。
    /// @param tokenA 交易对中的第一个 token。
    /// @param tokenB 交易对中的第二个 token。
    /// @return pair 新部署的 pair 地址。
    function createPair(address tokenA, address tokenB) external returns (address pair) {
        /*
            CREATE2 创建 Pair 时，token 顺序必须固定。

            否则：
            - (A, B) 和 (B, A) 会得到不同 salt
            - 地址就不再唯一

            所以先排序，再：
            1. 计算预测地址
            2. 检查该地址是否已经有代码
            3. 用相同 salt 进行 CREATE2 部署
        */
        if (tokenA == tokenB) revert IdenticalAddresses();
        (address token0, address token1) = _sortTokens(tokenA, tokenB);
        if (token0 == address(0)) revert FactoryZeroAddress();

        pair = pairFor(token0, token1);
        if (pair.code.length != 0) revert PairExists();

        bytes32 salt = keccak256(abi.encodePacked(token0, token1));
        pair = address(new ReyPair{salt: salt}(token0, token1));
        ReyPair(pair).setFeeRecipient(feeRecipient);
        allPairs.push(pair);

        emit PairCreated(token0, token1, pair, allPairs.length);
    }

    /// @notice 更新工厂级默认协议费接收器，并同步到已有所有 pair。
    /// @param feeRecipient_ 新的费用接收器地址。
    function setFeeRecipient(address feeRecipient_) external onlyOwner {
        feeRecipient = feeRecipient_;
        uint256 length = allPairs.length;
        for (uint256 i = 0; i < length; ++i) {
            ReyPair(allPairs[i]).setFeeRecipient(feeRecipient_);
        }
        emit FeeRecipientUpdated(feeRecipient_);
    }

    /// @notice 返回当前已经创建的 pair 数量。
    /// @return 当前 pair 总数。
    function allPairsLength() external view returns (uint256) {
        return allPairs.length;
    }

    /// @notice 对两个 token 地址做排序，确保 (A,B) 和 (B,A) 得到同一组顺序。
    /// @param tokenA 第一个 token。
    /// @param tokenB 第二个 token。
    /// @return token0 较小地址的 token。
    /// @return token1 较大地址的 token。
    function _sortTokens(address tokenA, address tokenB) internal pure returns (address token0, address token1) {
        (token0, token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
    }
}
