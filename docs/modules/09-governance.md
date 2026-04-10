# 治理层

对应代码：
- `src/governance/Governor.sol`
- `src/governance/Timelock.sol`
- `src/governance/GaugeController.sol`

## 先用一句话理解治理
治理层可以理解成“协议的议会 + 延迟执行系统”。

不是谁想改参数就能马上改，  
而是要：

1. 提案
2. 投票
3. 排队等待
4. 到时间后执行

## 这个模块先学什么
建议顺序：

1. `GaugeController.sol`
2. `Governor.sol`
3. `Timelock.sol`

先看最直观的“投票给哪个池子更多奖励”，  
再看完整治理流程，最后看延迟执行。

## 1. GaugeController 核心代码讲解

### 它像什么
它像“奖励投票面板”。

veRTK 持有人可以把自己的票投给不同的 gauge，  
告诉系统“奖励更应该发去哪里”。

### 先看哪些函数

- `vote(...)`
- `checkpoint(...)`

### 小白理解
如果你把票投给某个池子，  
本质上是在说：

“我希望协议把更多激励资源给这个方向。”

## 2. Governor 核心代码讲解

### 它像什么
它像“正式提案系统”。

主要负责：

- 发起提案
- 记录投票
- 统计结果
- 通过后进入执行流程

### 先看哪些函数

- `propose(...)`
- `castVote(...)`
- `queue(...)`
- `execute(...)`

### 小白理解
你可以把它理解成公司内部重大决策流程：

- 先有人提案
- 再让有投票权的人表态
- 通过后也不是立刻改，而是进入等待期

## 3. Timelock 核心代码讲解

### 它像什么
它像“冷静期保险箱”。

提案通过后，不会立即执行，  
而是先排队，等延迟时间到了才能执行。

### 为什么必须有它
因为治理本身也可能出错。  
延迟执行可以给社区一个观察和反应窗口。

### 先看哪些函数

- `queueTransaction(...)`
- `executeTransaction(...)`

## 4. 文档配合代码怎么读

先看：

- `GaugeController.vote()`
- `Governor.propose()`
- `Governor.castVote()`
- `Governor.execute()`
- `Timelock.executeTransaction()`

你要回答的问题是：

- veRTK 为什么能决定奖励方向
- 为什么治理提案不能立刻执行
- Timelock 为什么是安全层
