# RemoveMergedBranches · 删除已合并的本地分支

| 项 | 值 |
|---|---|
| Tier | T1（完全可逆） |
| 关联维度 | D3 悬置/已合并未删分支 |
| requiresCapabilities | `not-bare`, `not-in-rebase` |
| 顺序 | 20 |

## 治什么病

`feature-x` 早已合并进 main，分支却一直留着。积少成多后分支列表失去信噪比，
"哪些分支还有未合并工作"这个判断变得不可用。

## 判定依据（只读）

```
git for-each-ref --merged=<默认分支> --format=%(refname:short)|%(objectname) refs/heads/
```

**为什么不用 `git branch --merged`**：该命令在游离 HEAD 状态下会额外输出
伪引用 `(HEAD detached at <sha>)`，它不是真实分支，会被误当成"可删除的已合并分支"，
导致执行时 `git branch -d` 失败。`for-each-ref` 只遍历 `refs/heads/` 下的真实引用。

排除项：
- 默认分支本身（`Get-DefaultBranchName`：先 `refs/remotes/origin/HEAD`，退化为 main/master）
- 被 `git worktree` 占用的分支（`git worktree list --porcelain` 中的 `branch refs/heads/*`）

## 执行

```
git branch -d <name>
```

用 `-d` 而**不是** `-D`：未合并的分支会被 git 自己拒绝，这是第二道保险。
本组件永不删除未合并分支。

## 补偿

```
git branch <name> <sha>
```

sha 来自 before 快照。分支已存在则跳过（幂等）。

## 风险与边界

- 不删远端分支，不 push
- 不碰未合并分支
- rebase 进行中不适用（`not-in-rebase` 门禁）