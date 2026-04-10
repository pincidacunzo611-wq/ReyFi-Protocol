# 债券层

对应代码：
- `src/bonds/BondDepository.sol`
- `src/bonds/BondPricing.sol`
- `src/bonds/BondTreasury.sol`

## 先用一句话理解债券
债券模块可以理解成“协议自己开了一个融资窗口”。

用户把某种资产交给协议，  
协议承诺你未来可以按规则拿到 RTK。

## 这个模块先学什么
建议顺序：

1. `BondPricing.sol`
2. `BondDepository.sol`
3. `BondTreasury.sol`

先看价格怎么算，再看用户怎么买债券，最后看协议把收到的钱放到哪里。

## 1. BondPricing 核心代码讲解

### 它像什么
它像“债券报价器”。

它会决定：

- 这次债券卖 RTK 时打多少折
- 用户交进来的资产能换到多少未来 RTK

### 先看哪些函数

- `bondPrice(...)`
- `payoutFor(...)`

### 小白理解
债券通常会给一点折价，  
因为用户不是立刻拿到 RTK，而是愿意等一段时间。

## 2. BondDepository 核心代码讲解

### 它像什么
它像“债券购买柜台”。

主要负责：

- 创建债券市场
- 让用户购买
- 记录 vesting
- 允许用户到时间后赎回

### 先看哪些函数

- `createMarket(...)`
- `deposit(...)`
- `redeem(...)`

### vesting 怎么理解
你不是买完马上全拿走，  
而是要等一段时间，或者线性释放。

这就像：

- 你现在认购了一份未来折价领取 RTK 的合约
- 不是立刻兑付，而是按时间慢慢到手

## 3. BondTreasury 核心代码讲解

### 它像什么
它像“协议储备金仓库”。

用户买债券时交上来的资产，不会凭空消失，  
而是进入协议储备。

### 先看哪些函数

- `deposit(...)`
- `withdraw(...)`

### 小白理解
协议发 RTK，不应该只靠空喊。  
债券模块的意义之一，就是让协议能换到真实资产作为储备。

## 4. 文档配合代码怎么读

先看：

- `BondPricing.payoutFor()`
- `BondDepository.deposit()`
- `BondDepository.redeem()`

你要回答的问题是：

- 用户为什么愿意买债券
- 协议为什么要用折价换时间
- 用户交进来的资产最后去了哪里
