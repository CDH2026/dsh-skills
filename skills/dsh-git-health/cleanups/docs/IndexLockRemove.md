# IndexLockRemove · 清除陈旧 index.lock

| 项 | 值 |
|---|---|
| Tier | T2（需快照兜底） |
| 关联维度 | D24 index.lock 残留 |
| requiresCapabilities | `not-bare` |
| 顺序 | 60 |
| 门槛 | `-MinIndexLockAgeMin`（默认 60 分钟） |

## 治什么病

上次 git 操作被强杀，留下 `.git/index.lock`。此后**所有** git 操作都报
`Unable to create ... index.lock: File exists`——"仓库突然不能用了"最常见的原因。

## 判定依据（只读）

读 `.git/index.lock` 是否存在及其 mtime 龄期。

## 双保险

1. **龄期门槛**：不足 `-MinIndexLockAgeMin` 分钟 → 返回 `skipped_locked`，不动任何东西。
   刚创建的锁通常是 git 正在运行的标志，删掉会损坏并发操作。
2. **先入隔离区**：`Move-ToQuarantine` 把锁文件移进隔离区并记 sha256，
   进 `manifest.json`（原路径 / sha256 / repo / actionId / retentionDays）。

## 执行

```
Move-ToQuarantine <index.lock>
```

即"移走"而非"删除"。锁文件内容进隔离区，可追溯。

## 补偿

从隔离区按 actionId 找回副本，复制回原路径。锁文件已存在则 `noop`。

## 死锁规避

`.git/index.lock` 的存在本身会被仓库级锁检查当成"他人正在操作"。
`Invoke-RepoTransaction` 检测到本批次含 `IndexLockRemove` 时会传
`-SkipIndexLockCheck`，否则本组件永远无法执行（自相矛盾的死锁）。