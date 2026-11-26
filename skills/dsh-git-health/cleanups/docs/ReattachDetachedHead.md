# ReattachDetachedHead · 游离 HEAD 切回分支

| 项 | 值 |
|---|---|
| Tier | T1（完全可逆） |
| 关联维度 | D11 游离 HEAD |
| requiresCapabilities | `not-bare`, `not-in-rebase` |
| 顺序 | 30 |

## 治什么病

`git checkout <sha>` 之后忘了切回分支，新提交不在任何分支上。一旦切走，
这些提交就变成不可达对象，最终被 gc 清掉——这是最常见也最难挽回的 lost-commit 场景。

## 判定依据（只读）

```
git symbolic-ref --short -q HEAD   # 非 0 或空输出 → 游离
git status --porcelain             # 必须为空（工作区干净）
```

**工作区不干净时不适用**：切换分支会把改动带过去或触发冲突，那属于修改用户工作区，
违反"不修改 tracked/untracked 文件内容"的红线。

## 执行

```
git switch <默认分支>
```

用 `switch` 而非 `checkout`：语义明确（只切分支），不会误动文件。
**不加 `-f`**：那会覆盖工作区，绝不使用。

## 补偿

```
git switch --detach <原HEAD sha>
```

精确回到原来的游离状态，用户不会因为"被切走"丢失任何上下文。
工作区不干净时返回 `manual_required` 并给出手工命令，不强行切换。

## 幂等性

已处于该 sha 的游离态 → undo 返回 `noop`；已在分支上 → apply 返回 `noop`。