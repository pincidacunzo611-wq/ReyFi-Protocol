# 核心层

对应代码：
- `src/core/RTKToken.sol`
- `src/core/veRTK.sol`
- `src/core/CoreVault.sol`
- `src/core/FeeDistributor.sol`
- `src/core/RewardController.sol`

## 先用一句话理解核心层
如果把整个项目想成一家公司，那核心层就是“总部”。

- `RTKToken` 是公司发行的积分币
- `veRTK` 是长期会员卡
- `CoreVault` 是总金库
- `FeeDistributor` 是财务分账系统
- `RewardController` 是奖励调度中心

你后面看到的 DEX、借贷、永续、期权，很多都只是“业务部门”。  
它们赚到的钱、发出去的奖励、治理权，最后都会回到这里。

## 这个模块先学什么
建议阅读顺序：

1. `RTKToken.sol`
2. `veRTK.sol`
3. `CoreVault.sol`
4. `FeeDistributor.sol`
5. `RewardController.sol`

原因很简单：

- 先知道系统里的“基础代币”是什么
- 再知道“锁仓后为什么会有治理权和加成”
- 再知道“协议的钱放在哪里”
- 再知道“手续费怎么分”
- 最后知道“奖励怎么发出去”

## 1. RTKToken 核心代码讲解

### 它像什么
你可以把 `RTK` 想成这套系统里的“官方积分”。

不是任何人都能印，也不是想印多少就印多少。  
它更像公司总部授权发行的积分券。

### 你读代码时先看这几个地方

先看状态变量：

- `cap`
  代币总量上限。意思是系统最多只能发行这么多 RTK。
- `minters`
  哪些地址可以增发 RTK。你可以把它理解成“被授权的发币机器”。
- `weeklyEmission`
  每周理论排放量。奖励系统后面会参考它做发放。

再看函数：

- `constructor(...)`
  初始化总量上限、管理员等基本配置。
- `setMinter(address account, bool allowed)`
  给某个模块发“印币许可证”。
- `mint(address to, uint256 amount)`
  给别人增发 RTK。这里会检查调用者是不是 `minter`，也会检查总量不能超过 `cap`。
- `burn(address from, uint256 amount)`
  销毁 RTK。
- `epochEmission()`
  返回当前设计里的周期排放量。

### 小白怎么理解 mint 为什么要管这么严
如果任何人都能 `mint()`，那这个币就没有经济约束了。

打个比方：

- 正常情况：公司总部按规则发积分
- 失控情况：任何员工都能自己印积分

后者的结果一定是积分快速贬值，所以合约里必须严格限制 `mint()`。

## 2. veRTK 核心代码讲解

### 它像什么
`veRTK` 不是另一种真正能自由转账的币，  
它更像一张“锁仓凭证 + 会员等级证明”。

你锁的 RTK 越多、锁得越久：

- 投票权越大
- 借贷或奖励里的 boost 越高

### 先看哪些状态变量

- `locks[user]`
  每个用户的锁仓信息。这里面通常会记录：
  - 锁了多少 RTK
  - 锁到什么时候
- `MAX_LOCK_DURATION`
  最长锁仓时间。这个值决定了“时间权重”的上限。

### 先看哪些函数

- `createLock(uint256 amount, uint256 unlockTime)`
  第一次创建锁仓。
- `increaseAmount(uint256 amount)`
  锁仓还没到期时，继续往里面加 RTK。
- `increaseUnlockTime(uint256 newUnlockTime)`
  不加钱，只把锁仓时间拉长。
- `withdraw()`
  到期后把原来的 RTK 提出来。
- `balanceOf(address user)`
  当前投票权。这个值通常不是恒定的，而是会随着时间衰减。
- `boostFactor(address user)`
  返回这个用户在系统里的加成系数。

### 核心数学怎么理解
文档里最常见的想法是：

`投票权 = 锁仓数量 × 剩余锁仓时间 / 最大锁仓时间`

不要把它想复杂，它只是在表达一句非常朴素的话：

- 锁得越多，说明你投入越多
- 锁得越久，说明你承诺越长

所以系统给你的权重就越大。

### 举个例子
两个人都锁了 `100 RTK`：

- A 锁 4 年
- B 锁 1 年

那 A 的权重就应该更高。  
因为系统认为 A 更像长期支持者。

## 3. CoreVault 核心代码讲解

### 它像什么
`CoreVault` 就像协议的总金库。

不同的是，它不是单纯记“谁存了多少钱”，而是会记“谁持有多少份额”。

### 为什么不用普通余额，要用 share
因为池子里的钱会变化。

打个比方：

- 你和朋友各出 1000 元开店
- 一开始总资产 2000
- 每人占 50%

过了一段时间店铺赚钱了，总资产变成 3000。  
这时候你真正拥有的，不是“最初放进去的 1000”，而是“这家店 50% 的份额”。

`CoreVault` 里的 `shares` 就是在做这件事。

### 先看哪些状态变量

- `totalShares`
  总份额。
- `userShares[user][asset]`
  某个用户在某个资产池里的份额。
- `totals[asset]`
  某个资产池的整体会计信息，通常包括：
  - 总资产
  - 已借出或已分配出去的资产
- `moduleDebt[module][asset]`
  某个模块从金库里拿走了多少某种资产。

### 先看哪些函数

- `deposit(asset, amount)`
  用户把资产放进金库，换到 shares。
- `withdraw(asset, shares)`
  用户交回 shares，换回对应资产。
- `allocateToModule(asset, amount, module)`
  金库把资金拨给某个业务模块。
- `repayFromModule(asset, amount, module)`
  模块把资产还回金库。
- `utilizationBps(asset)`
  查看某个资产当前使用率。

### 核心数学怎么理解
最常见的是份额换算：

- 存入时：你拿到多少份额
- 提取时：你的份额能换回多少资产

直觉上就是：

- 池子越大，你同样的份额越值钱
- 池子亏了，你的份额价值也会下降

所以 `share` 本质上是在表示“你占这个池子多少比例”。

## 4. FeeDistributor 核心代码讲解

### 它像什么
它就是财务分账系统。

系统里的手续费不会一直堆在原地，而是要重新分配到不同用途。

### 你先看哪几个函数

- `notifyFeeReceived(asset, amount)`
  某个模块把手续费上报给分账器。
- `distribute(asset)`
  真正把手续费按比例拆出去。

### 这段逻辑像什么
像公司月底结账：

- 先确认这月总共收了多少
- 再按照规则分给不同部门

比如项目里常见的是：

- 50% 给 Vault
- 30% 给 ve 持有人路线
- 10% 给 Treasury
- 10% 给 Buyback

### 为什么这一步重要
因为这决定了“协议赚到的钱最后流到哪里”。

这不是单纯做账，而是在决定系统的长期激励方向。

## 5. RewardController 核心代码讲解

### 它像什么
它像“奖励调度中心”。

它不一定负责直接把奖励发给最终用户，  
它更像是先决定“这一周奖励先分给哪些池子”。

### 先看哪些状态变量

- `gaugeWeights[gauge]`
  每个奖励池子的权重。
- `totalWeight`
  所有池子的总权重。
- `lastDistributedEpoch`
  上次已经分发到哪个周期。

### 先看哪些函数

- `setGaugeWeight(gauge, weight)`
  设置某个池子的权重。
- `distributeEpoch(emission)`
  把某一轮奖励按权重分给不同池子。

### 核心数学怎么理解
假设这周总奖励是 `100 RTK`：

- 池子 A 权重 70
- 池子 B 权重 30

那最后就是：

- A 分到 70
- B 分到 30

本质就是这句：

`某池奖励 = 总奖励 × 该池权重 / 总权重`

这个公式很重要，因为它决定了协议把新增代币主要补贴到哪里。

## 6. 核心层整体资金流程

你可以先用下面这条线把整个模块串起来：

1. `RTKToken` 定义系统里的核心代币
2. 用户把 RTK 锁进 `veRTK`
3. 系统业务收入进入 `FeeDistributor`
4. `FeeDistributor` 按规则分流
5. `RewardController` 按权重把新奖励发给各个池子
6. `CoreVault` 负责沉淀和管理系统资金

## 7. 文档配合代码怎么读

建议你真的把代码打开，对着下面顺序读：

### 第一步：读 `RTKToken.sol`
先看：

- `cap`
- `minters`
- `mint()`
- `setMinter()`

你要回答的问题是：

- 谁能发币？
- 为什么不能乱发？

### 第二步：读 `veRTK.sol`
先看：

- `locks`
- `createLock()`
- `increaseAmount()`
- `increaseUnlockTime()`
- `balanceOf()`
- `boostFactor()`

你要回答的问题是：

- 为什么锁得更久权重更大？
- 为什么时间会影响治理权？

### 第三步：读 `CoreVault.sol`
先看：

- `totalShares`
- `deposit()`
- `withdraw()`
- `allocateToModule()`

你要回答的问题是：

- 为什么这里不用普通余额？
- 为什么份额比“本金”更重要？

### 第四步：读 `FeeDistributor.sol`
先看：

- `notifyFeeReceived()`
- `distribute()`

你要回答的问题是：

- 手续费为什么不直接躺在原模块里？
- 为什么协议要统一分账？

### 第五步：读 `RewardController.sol`
先看：

- `gaugeWeights`
- `setGaugeWeight()`
- `distributeEpoch()`

你要回答的问题是：

- 奖励为什么要按权重发？
- 权重背后代表协议支持哪个方向？

## 8. 你读完核心层后，应该能说清楚什么
如果你真的学进去了，你应该能用自己的话讲清这几件事：

- RTK 是什么，为什么有上限
- veRTK 为什么会和锁仓时间有关
- Vault 为什么用份额
- 手续费为什么要统一拆分
- 奖励为什么不能平均乱发
