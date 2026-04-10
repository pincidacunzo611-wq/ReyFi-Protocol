# 永续合约层

对应代码：
- `src/futures/FundingRate.sol`
- `src/futures/FuturesVault.sol`
- `src/futures/PerpetualMarket.sol`
- `src/futures/FuturesLiquidator.sol`

## 先用一句话理解永续
永续合约就是“不需要真的买到现货，也能做涨跌方向交易”的市场。

你不是在真的拿走 BTC，  
你是在押注“价格往哪边走”。

## 这个模块先学什么
建议顺序：

1. `PerpetualMarket.sol`
2. `FundingRate.sol`
3. `FuturesVault.sol`
4. `FuturesLiquidator.sol`

先看交易主流程，再看资金费，再看谁给这个市场兜底，最后看清算。

## 1. PerpetualMarket 核心代码讲解

### 它像什么
它像“永续交易所主引擎”。

主要负责：

- 开仓
- 平仓
- 计算盈亏
- 处理资金费
- 收手续费

### 先看哪些函数

- `openPosition(...)`
- `closePosition(...)`
- `liquidate(...)`

### 小白怎么理解永续仓位
比如你开了一个多单：

- 不是你真的买到了现货
- 而是你和市场约定：如果价格涨，你赚钱；如果价格跌，你亏钱

### 盈亏公式怎么理解
最直观的理解是：

- 多单：价格涨就赚，价格跌就亏
- 空单：价格跌就赚，价格涨就亏

所以代码里无非是在做：

- 方向判断
- 开仓价和现在价格比较
- 再乘你的仓位大小

## 2. FundingRate 核心代码讲解

### 它像什么
它像“市场平衡器”。

如果市场上做多的人特别多，  
系统会让多头多付一点资金费给空头。

反过来也一样。

### 为什么要有资金费
因为永续没有到期日。  
如果没有一个平衡机制，价格可能长期偏离现货。

### 先看哪些函数

- `currentRate(...)`
  看当前资金费率。
- `updateSkew(...)`
  更新多空失衡程度。

### 小白理解
你可以把它想成：

- 某边人太挤了
- 那边就要多交一点“拥挤费”

这样系统就会鼓励另一边的人进来，市场更平衡。

## 3. FuturesVault 核心代码讲解

### 它像什么
它像“永续市场的风险资金池”。

交易者赚钱时，钱可能从这里出。  
交易者亏钱时，钱也可能回到这里。

### 先看哪些函数

- `deposit(...)`
- `withdraw(...)`
- `reserve(...)`
- `settlePnl(...)`

### 小白理解
它像一个保险箱，专门给永续交易市场承接盈亏波动。

## 4. FuturesLiquidator 核心代码讲解

### 它像什么
它像风险巡逻员。

当某个仓位保证金不够撑住风险时，  
它可以触发清算。

### 为什么必须有它
不然亏损仓位可能继续拖着不处理，  
最后把市场资金池拖坏。

## 5. 文档配合代码怎么读

先读 `PerpetualMarket.sol` 里的：

- `openPosition()`
- `closePosition()`
- `liquidate()`

再去看：

- `FundingRate.currentRate()`
- `FuturesVault.settlePnl()`

你要回答的问题是：

- 永续和现货到底差在哪
- 为什么永续需要资金费
- 交易者赚亏的钱最终从哪里来、到哪里去
