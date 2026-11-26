# StashToBundle · stash 归档为 patch + 保护 ref

| 项 | 值 |
|---|---|
| Tier | T2（需快照兜底） |
| 关联维度 | D2 脏工作区/Stash |
| requiresCapabilities | `not-bare` |
| 顺序 | 80 |

## 治什么病

stash 只挂在 `refs/stash` 及 reflog 上。`git stash drop`、`git gc` 或
reflog expire 之后可能**永久丢失**——用户往往几天后才发现自己有未提交的工作在里面。

## 与"删 stash"的区别（重要）

本组件**不删任何 stash**。它做的是给 stash 加保险：

1. `refs/health-archive/stash-<n>` 包装 ref —— 即使 stash 被 drop，commit 仍被这个 ref 持有
2. `stash-<n>.patch` 落到隔离区 —— 可直接 `git apply` 恢复成工作区改动

真正删除 stash 属 T3，本组件不做。

## 判定依据（只读）

```
git stash list --format=%gd|%H|%gs
git for-each-ref --format=%(refname)|%(objectname) refs/health-archive/
```

存在未归档的 stash（其 sha 不在 health-archive 中）即适用。

## 执行

```
git update-ref refs/health-archive/stash-<n> <sha>
git stash show -p <sha> > <quarantine>/stash-<n>.patch
```

patch 导出失败不致命（ref 已持有 commit，信息未丢）。

## 补偿

删除 `refs/health-archive/*` 与对应 patch 文件；**原 stash 不动**。