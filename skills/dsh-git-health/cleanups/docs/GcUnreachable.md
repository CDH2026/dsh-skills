# GcUnreachable · 回收不可达对象（危险）

| 项 | 值 |
|---|---|
| Tier | **T3（不可逆）** |
| 关联维度 | D5 对象库完整性/体积 |
| requiresCapabilities | `not-in-rebase` |
| minGitVersion | 2.15 |
| 顺序 | 100 |
| 门槛 | 可 prune 对象 ≥ 100 个 |

## 为什么是 T3

`git gc --prune=now` 删掉的对象无法从 reflog 恢复。这不是"可以再跑一次就回来"的操作。

## 强制前置条件（缺一即拒绝）

1. `git bundle create <quarantine>/mirror.bundle --all` —— 全量镜像
2. `git bundle verify <quarantine>/mirror.bundle` —— 校验通过
3. 两步都成功，才允许 `git gc --prune=now`

任一步失败 → 返回 `skipped_capability`，**不改动任何东西**。安全优先于清理收益。

## 门禁

编排器要求同时给出：
- `-Tier All`
- `-ConfirmTier3`
- `-HumanPassphrase "I_UNDERSTAND"`

缺任一项，动作在计划阶段即被 `rejected`（不是执行到一半才拒绝）。

## 补偿

**不做自动补偿**。那会给人虚假的安全感。返回 `manual_required` 并给出可执行的重建指引：

```
git clone '<quarantine>/mirror-<actionId>.bundle' '<新路径>'
git bundle verify '<quarantine>/mirror-<actionId>.bundle'
```

原仓库保持当前状态，不做任何进一步修改。