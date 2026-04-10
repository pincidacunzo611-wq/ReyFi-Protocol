# 项目文档索引

这套文档面向第一次系统阅读本仓库的人，重点不是把所有公式一次性讲完，而是先把模块职责、资金流和权限流理清楚。

## 推荐阅读顺序

1. `modules/01-core.md`
2. `modules/02-oracle.md`
3. `modules/03-dex.md`
4. `modules/04-lending.md`
5. `modules/05-leverage.md`
6. `modules/06-futures.md`
7. `modules/07-options.md`
8. `modules/08-bonds.md`
9. `modules/09-governance.md`
10. `modules/10-periphery.md`

## 读代码时优先回答的三个问题

1. 这个模块解决什么业务问题。
2. 资金从哪里进来，又往哪里流出。
3. 哪些地址有权限改参数、分配奖励或执行敏感操作。

## DEX 模块更新说明

`docs/modules/03-dex.md` 已按当前实现更新，里面的 `LPStaking` 不再按“一个合约只服务一个 LP token”来介绍，而是按“一个合约管理多个 LP 池，同时兼容 pool 0 旧接口”来说明。

如果你要先读和流动性、挖矿奖励相关的代码，建议顺序是：

1. `src/dex/ReyFactory.sol`
2. `src/dex/ReyPair.sol`
3. `src/dex/ReyRouter.sol`
4. `src/dex/LPStaking.sol`
5. `test/Phase1.t.sol`
6. `test/Phase6LPStakingMulti.t.sol`
