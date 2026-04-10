# 借贷层

对应代码：
- `src/lending/LendingPool.sol`
- `src/lending/InterestRateModel.sol`
- `src/lending/RToken.sol`
- `src/lending/DebtToken.sol`
- `src/lending/LiquidationEngine.sol`

## 先用一句话理解借贷层
借贷层就是这套系统里的“链上银行”。

它同时想满足两类人：

- 存钱的人想赚利息
- 借钱的人想拿到资金

但银行不能乱借，所以一定要做风控。

## 这个模块先学什么
建议顺序：

1. `LendingPool.sol`
2. `InterestRateModel.sol`
3. `RToken.sol`
4. `DebtToken.sol`
5. `LiquidationEngine.sol`

先看主流程，再看利率，再看存款凭证和债务凭证，最后看清算。

## 1. LendingPool 核心代码讲解

### 它像什么
它像“银行主柜台”。

几乎所有核心动作都在这里发生：

- 存钱
- 借钱
- 还钱
- 计算账户风险
- 判断是否能清算

### 先看哪些状态变量

- `markets[asset]`
  某个资产市场的配置和账本。
- `userCollateral[user][asset]`
  某个用户押了多少某资产作为抵押。
- `userDebt[user][asset]`
  某个用户欠了多少某资产。

### 先看哪些函数

- `listMarket(params)`
  上线一个可借贷市场。
- `supply(asset, amount)`
  存入资产。
- `borrow(asset, amount)`
  借出资产。
- `repay(asset, amount)`
  偿还债务。
- `liquidate(user, debtAsset, collateralAsset, repayAmount)`
  清算危险账户。
- `accountLiquidity(user)`
  计算某个账户的整体安全垫。

### 核心风控怎么理解
借贷不是“你想借多少就借多少”。  
系统会拿你的抵押物价格乘一个折扣，算出安全可借额度。

这就是为什么要有：

- 抵押价值
- 债务价值
- 健康度

### 举个例子
你押了价值 1000 美元的资产，  
系统只认可其中 80% 作为安全垫。

那你真正可依赖的抵押价值就不是 1000，  
而是 800。

如果你已经借了 900，  
系统就会认为你风险过高。

## 2. InterestRateModel 核心代码讲解

### 它像什么
它像银行墙上的动态利率牌。

池子里钱很多、借款需求不高时：

- 利率可以低一点

池子里钱快被借空时：

- 利率就要升高

### 先看哪些函数

- `borrowRate(utilization)`
  根据利用率算借款利率。
- `supplyRate(utilization, reserveFactor)`
  根据利用率和储备比例算存款收益率。

### kink 模型怎么理解
你可以把它想成“有一个拐点”。

- 拐点前：资金还比较宽松，利率涨得慢
- 拐点后：流动性紧张，利率涨得快

### 为什么要这样设计
这是为了逼系统在资金紧张时自动降温。

如果利率不快速上升：

- 更多人还会继续借
- 池子可能越来越空

## 3. RToken 核心代码讲解

### 它像什么
它像“银行存单”。

你把资产存入借贷池后，  
系统会给你一个凭证，证明你在这个市场里存了钱。

### 先看哪些函数

- `mint(to, amount)`
  给存款人记存单。
- `burn(from, amount)`
  取款时销毁对应存单。

### 小白怎么理解
它不是额外给你的奖励币，  
而是“你存款这件事的收据”。

## 4. DebtToken 核心代码讲解

### 它像什么
它像“贷款记录单”。

你借钱后，系统要记住：

- 你欠了什么资产
- 你欠了多少

### 先看哪些函数

- `mint(to, amount)`
  新增债务。
- `burn(from, amount)`
  偿还债务时减少记录。

### 为什么要单独拆一个 DebtToken
因为“我存了多少钱”和“我欠了多少钱”是两套完全不同的账。

这两件事必须分开记，不能混。

## 5. LiquidationEngine 核心代码讲解

### 它像什么
它像银行的风险处理部门。

当某个账户危险到可能还不上钱时，  
系统允许清算人帮它还一部分债，再拿走一部分抵押物。

### 先看哪些函数

- `liquidate(...)`
  触发清算流程。

### 为什么清算不是“坏事设计”
很多小白会觉得清算很残酷，  
但如果没有清算，坏账会一直留在系统里。

坏账一多：

- 存钱的人可能取不出钱
- 借贷池会空掉
- 整个协议都会被拖垮

所以清算其实是借贷协议的安全阀。

## 6. 文档配合代码怎么读

### 第一步：读 `LendingPool.sol`
先看：

- `markets`
- `supply()`
- `borrow()`
- `repay()`
- `accountLiquidity()`
- `liquidate()`

你要回答的问题是：

- 钱是怎么存进去的？
- 借钱前系统检查了什么？
- 为什么有的人会被拒绝借款？

### 第二步：读 `InterestRateModel.sol`
先看：

- `borrowRate()`
- `supplyRate()`

你要回答的问题是：

- 为什么池子越紧张利率越高？
- 为什么利率模型能帮助控制风险？

### 第三步：读 `RToken.sol` 和 `DebtToken.sol`
你要回答的问题是：

- 为什么存款和债务要分开记？
- 为什么它们都做成 token 凭证？

### 第四步：读 `LiquidationEngine.sol`
你要回答的问题是：

- 系统什么时候允许别人来清算？
- 清算人为什么愿意出手？

## 7. 你读完借贷层后，应该能说清楚什么

- 为什么借钱一定要抵押
- 为什么抵押物要打折计算
- 健康度为什么重要
- 利率为什么会随利用率变化
- 清算为什么是借贷协议必须有的机制
