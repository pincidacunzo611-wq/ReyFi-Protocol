# 外围层

对应代码：
- `src/periphery/CrossModuleRouter.sol`
- `src/periphery/Multicall.sol`
- `src/periphery/PositionViewer.sol`

## 先用一句话理解外围层
外围层可以理解成“给用户更好用的操作入口和信息面板”。

底层模块很多，  
如果让用户每一步都自己拼调用，会非常痛苦。  
外围层就是把这些动作包装得更顺手。

## 这个模块先学什么
建议顺序：

1. `PositionViewer.sol`
2. `Multicall.sol`
3. `CrossModuleRouter.sol`

先看“怎么读信息”，再看“怎么批量调”，最后看“一键组合操作”。

## 1. PositionViewer 核心代码讲解

### 它像什么
它像“总览面板”。

它把多个模块里的信息拼起来，让前端一次就能读到。

### 先看哪些函数

- 各种 `get...View()` 或聚合查询函数

### 小白理解
它不负责改状态，  
主要是把本来分散在很多合约里的信息集中展示出来。

## 2. Multicall 核心代码讲解

### 它像什么
它像“批处理按钮”。

你本来要连续点很多次操作，  
现在可以打包成一次调用。

### 先看哪些函数

- `aggregate(...)`

### 小白理解
就像你在手机上一次提交多个表单，  
不用一个一个手动发。

## 3. CrossModuleRouter 核心代码讲解

### 它像什么
它像“跨部门总服务台”。

它会把多个模块串起来，做一键式操作。

比如：

- 存款 + 借贷 + 加 LP
- 存入 RTK 后自动锁成 veRTK
- 永续和期权的组合操作

### 先看哪些函数

- `depositAndAutoLock(...)`
- 其他跨模块组合函数

### 小白理解
这个合约最像现实里的“套餐办理入口”。

你不需要自己去三个窗口排队，  
它帮你把三四步动作串起来一次做完。

## 4. 文档配合代码怎么读

先看：

- `PositionViewer` 里的聚合读取函数
- `Multicall.aggregate()`
- `CrossModuleRouter` 里名字最长、最像“一键操作”的函数

你要回答的问题是：

- 为什么大型协议都需要 viewer
- 为什么 multicall 能减少前端交互复杂度
- 为什么用户体验层也值得单独做成合约
