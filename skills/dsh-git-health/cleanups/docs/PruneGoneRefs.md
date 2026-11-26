# PruneGoneRefs · 剪除 gone 远程跟踪引用

| 项 | 值 |
|---|---|
| Tier | T1（完全可逆） |
| 关联维度 | D3 悬置/已合并未删分支 |
| requiresCapabilities | `not-bare` |
| 顺序 | 10 |

## 治什么病

远端分支被删掉后，本地 `refs/remotes/<remote>/<branch>` 仍然留着。之后每次
`git fetch` 会反复提示 `deleted`，分支列表里出现"幽灵分支"，让人误以为还有未同步的工作。

## 判定依据（只读）

```
git for-each-ref --format=%(refname:short)|%(objectname)|%(upstream:track) refs/remotes/
```

只要有一行的 upstream track 含 `[gone]` 即判定适用。

## 执行

```
git update-ref -d refs/remotes/<remote>/<branch> <expected-sha>
```

传入期望 sha 是刻意的安全措施：若该引用已被外部改动，`update-ref -d` 会失败而不是误删。

## 补偿

用 before 快照里记录的 ref→sha 表逐个复原：

```
git update-ref refs/remotes/<remote>/<branch> <sha>
```

**不依赖 reflog**：reflog 可能已被清理，只有显式记录的 sha 才可靠。
若引用已存在且 sha 与 before 不一致，返回 `manual_required` 而不是强行覆盖
（Saga 不保证隔离性，外部改动必须交给人判断）。

## 幂等性

- 第二次 `Test-CleanupApplicability` 返回 false → apply 返回 `noop`
- undo 时若引用已存在且 sha 相同 → 返回 `noop`