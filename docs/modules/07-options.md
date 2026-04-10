# 期权层

对应代码：
- `src/options/OptionsPricing.sol`
- `src/options/OptionsVault.sol`
- `src/options/OptionsSettlement.sol`
- `src/options/OptionsMarket.sol`

## 先用一句话理解期权
期权可以理解成“你花一笔保费，买一个未来的选择权”。

最常见的理解方式是保险：

- 你先交保费
- 如果后面真的发生对你有利的行情，你可以行权获利
- 如果没发生，那你最多亏保费

## 这个模块先学什么
建议顺序：

1. `OptionsPricing.sol`
2. `OptionsMarket.sol`
3. `OptionsVault.sol`
4. `OptionsSettlement.sol`

先看价格怎么来的，再看怎么买，再看谁来做卖方，最后看到期怎么结算。

## 1. OptionsPricing 核心代码讲解

### 它像什么
它像“保费计算器”。

一个期权值多少钱，不是拍脑袋决定的。  
它至少会受到这些东西影响：

- 标的当前价格
- 行权价
- 距离到期还有多久
- 波动率设定

### 先看哪些函数

- `quotePremium(...)`
  给出买期权要交多少保费。

### 小白怎么理解
越可能赚钱的期权，通常越贵。  
就像越容易出险的保险，保费往往越高。

## 2. OptionsMarket 核心代码讲解

### 它像什么
它像“期权交易大厅”。

主要负责：

- 买入期权
- 行权
- 到期结算

### 先看哪些函数

- `buyOption(...)`
- `exercise(...)`
- `settleExpiredOption(...)`

### 举个例子
比如你花保费买了一个看涨期权：

- 行权价是 100
- 到期时市场价变成 130

那你就有价值。  
因为你相当于拥有“按 100 买”的权利。

如果到期市场价只有 90，  
这个权利就没什么价值了。

## 3. OptionsVault 核心代码讲解

### 它像什么
它像“期权卖方资金池”。

买方赚钱时，需要有人出钱赔付。  
这个资金池就是系统里的卖方承接者。

### 先看哪些函数

- `deposit(...)`
- `withdraw(...)`
- `lockLiquidity(...)`
- `payoff(...)`

### 小白理解
你可以把它看成一个保险公司准备金账户。

## 4. OptionsSettlement 核心代码讲解

### 它像什么
它像“到期结算员”。

它负责根据到期价格，算出这张期权到底值不值钱、值多少钱。

### 先看哪些函数

- `settlementValue(...)`

### 小白理解
它做的核心事只有一句：

“到期时，这张权利到底有没有内在价值？”

## 5. 文档配合代码怎么读

先读：

- `OptionsPricing.quotePremium()`
- `OptionsMarket.buyOption()`
- `OptionsMarket.exercise()`
- `OptionsSettlement.settlementValue()`

你要回答的问题是：

- 保费为什么不是固定的
- 买方为什么最多只亏保费
- 卖方为什么必须提前准备资金
