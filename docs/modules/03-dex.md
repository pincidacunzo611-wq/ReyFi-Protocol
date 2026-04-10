# DEX 交易层

对应代码：
- `src/dex/ReyFactory.sol`
- `src/dex/ReyPair.sol`
- `src/dex/ReyRouter.sol`
- `src/dex/LPStaking.sol`

## 先用一句话理解 DEX 模块

这层负责两件事：
1. 让用户在链上完成现货兑换和流动性管理。
2. 让提供流动性的用户可以继续把 LP token 存进奖励池，领取额外的 RTK 激励。

## 建议阅读顺序

1. `ReyFactory.sol`
2. `ReyPair.sol`
3. `ReyRouter.sol`
4. `LPStaking.sol`

顺着这个顺序看，会先理解“市场怎么创建”，再理解“池子里怎么做交换”，最后理解“LP 凭证为什么还能继续拿奖励”。

## 1. ReyFactory 在做什么

`ReyFactory` 是交易对工厂。它负责：
- 创建新的 `pair`
- 记录 `tokenA/tokenB -> pair` 的映射
- 保证同一对资产不会重复建多个池子

阅读重点：
- `createPair()`
- `getPair()`
- `pairFor()`

你需要看懂的是：为什么同一对币只应该有一个池子，以及为什么其他模块能提前算出 pair 地址。

## 2. ReyPair 在做什么

`ReyPair` 是真正存放两边资产并执行交换的池子。用户加流动性、移除流动性、兑换代币，核心状态都发生在这里。

阅读重点：
- `mint()`：用户加池后，给用户铸造 LP token
- `burn()`：用户销毁 LP token，换回底层两种资产
- `swap()`：执行兑换
- `getReserves()`：读取当前储备
- `_update()`：同步储备和价格累计值

你需要看懂的是：
- `x * y = k` 为什么会让价格自动变化
- 为什么大额交易会产生滑点
- 为什么 LP token 本质上是“池子份额凭证”

## 3. ReyRouter 在做什么

`ReyRouter` 是面向用户的路由层。它把底层多个步骤打包成更容易调用的入口。

阅读重点：
- `addLiquidity()`
- `removeLiquidity()`
- `swapExactTokensForTokens()`
- `getAmountsOut()`

你需要看懂的是：为什么普通用户通常不直接调 `Pair`，而是通过 `Router` 一次完成找池子、算路径和执行兑换。

## 4. LPStaking 在做什么

`LPStaking` 负责流动性挖矿奖励发放。用户先在 `ReyPair` 里拿到 LP token，再把 LP token 存到这里，领取额外的 `rewardToken`。

### 当前版本和旧版本的区别

旧版本是单池模型：
- 一个 `LPStaking` 合约只有一个 `stakingToken`
- 如果协议有多个 Pair，就要部署多个 Staking 合约

当前版本是多池模型：
- 一个 `LPStaking` 合约可以管理多个 LP 池
- 每个池子有独立的 `stakingToken`、`rewardRate`、`periodFinish`、`rewardPerTokenStored` 和 `totalSupply`
- 用户的质押余额、已结算奖励和待领取奖励都按 `poolId` 隔离

### 多池接口怎么用

如果要新增新的 LP 奖励池：
1. owner 调用 `addPool(stakingToken)` 注册新的 LP token。
2. owner 调用 `notifyRewardAmount(poolId, reward, duration)` 给该池配置奖励。
3. 用户调用 `stake(poolId, amount)` 把对应 LP token 存入指定池子。
4. 用户调用 `getReward(poolId)` 领取该池独立累计的奖励。

### 奖励结算流程怎么理解

核心变量有三个：
- `rewardRate`：每秒发多少奖励
- `rewardPerTokenStored`：到上次更新为止，每 1 个质押单位累计分到了多少奖励
- `userRewardPerTokenPaid`：某个用户上次结算时看到的累计值

结算时的顺序是：
1. 先把池子的全局奖励进度推进到当前时间。
2. 再根据用户当前余额和进度差，把新增奖励结算到 `rewards[poolId][user]`。
3. 更新 `userRewardPerTokenPaid`，避免下次重复计算。

### 读这份合约时建议盯住哪些函数

- `addPool()`：新增池子
- `stake(poolId, amount)`：存入 LP
- `withdraw(poolId, amount)`：取回 LP
- `getReward(poolId)`：领取奖励
- `notifyRewardAmount(poolId, reward, duration)`：开启新一轮奖励发放
- `rewardPerToken(poolId)`：看池子级别奖励进度
- `earned(poolId, user)`：看用户当前累计奖励

## 5. 建议配合哪些测试一起看

如果你想看“用户怎么和这些合约交互”，建议同时读：
- `test/Phase1.t.sol`：基础的 DEX 与 LP 质押流程
- `test/Phase6LPStakingMulti.t.sol`：多池模式、pool 0 兼容接口、多池隔离记账

## 6. 看完这一层后，你应该能回答的问题

- 为什么一个 Pair 会铸造 LP token
- 为什么 LP token 本质上代表池子份额
- 为什么多池 Staking 比“每个 Pair 部署一个 Staking 合约”更容易统一管理
- 为什么保留 pool 0 兼容接口可以降低升级成本
