# 退出码、stdout 契约与 JSON 字段字典

本文是脚本返回信息的**唯一权威说明**。文档写什么，脚本就是什么；两者不一致时以脚本为准并提单修正。

版本对应：脚本 `1.2.0` / JSON `meta.schemaVersion = "1.0"`。

---

## 1. 退出码

| 退出码 | 触发条件（脚本中的实际判定点） | 报告是否有效 |
|---|---|---|
| `0` | 扫描流程走完（**与是否发现高风险无关**） | 有效（可能是“部分可用”，见 `summary.failedCount`） |
| `1` | 参数校验失败（如 `-Format Csv` 被 `ValidateSet` 拒）、所有扫描根都不可访问 | **无效**：不会产出可用报告 |
| `2` | 触发熔断（连续 `-CircuitBreakerThreshold` 个仓库全部维度失败），或所有仓库的全部维度都失败 | 有文件但结论不可信 |

### 三条必须记住的契约

1. **发现高危不改变退出码。** `riskLevel=High` / `Critical` 之类的结论只体现在
   `summary.riskCounts` 与 `repositories[].riskLevel`。只判 `exitCode` 等于没看风险。
2. **部分仓库失败，退出码仍是 `0`。** 此时：
   - 该仓库 `status = "partial"`（`dimFailCount > 0` 或有 `errors`）；
   - `summary.failedCount > 0`；
   - 这些仓库的字段可能为空/默认值，结论按“部分可用”处理。
3. **shim 原样透传退出码。** `scripts/git-health.ps1` 用 `$LASTEXITCODE` 回传，
   重入 pwsh 时也不吞不改。

> 退出码 `1` 的具体情形：PowerShell 参数绑定失败（未知参数/非法枚举值）会由宿主直接
> 返回 1；扫描根全部不存在由脚本显式 `exit 1`。

---

## 2. stdout 契约

**stdout 前面全部是给人看的日志（横幅、进度、告警、路径），最后一行固定是一行压缩 JSON 摘要。**
机器读取一律以“最后一行”或 JSON 文件为准，**不要把整个 stdout 当 JSON 解析**。

最后一行示例（`-Compress`，单行）：

```json
{"format":"Json","jsonPath":"C:\\Users\\me\\AppData\\Local\\Temp\\GitHealthReport\\20261126-001234\\report.json","htmlPath":null,"exitCode":0,"exitCodeReason":"ok","summary":{"total":42,"diagnosed":40,"skipped":2,"failedCount":1,"riskCounts":{"High":2,"Medium":5,"Low":33,"Unknown":0},"avgRiskScore":18.3,"fromCache":0,"l2Repos":2}}
```

| 键 | 含义 |
|---|---|
| `format` | 本次 `-Format`（`Json` / `Html` / `Both`；`-WhatIf` 时为 `WhatIf`） |
| `jsonPath` | `report.json` 绝对路径；未产出为 `null` |
| `htmlPath` | `summary.html` 绝对路径；未产出为 `null` |
| `exitCode` | 脚本最终退出码（与进程退出码一致） |
| `exitCodeReason` | `ok` / `circuit-breaker` / `all-dimensions-failed` / `whatif` |
| `summary` | 与 JSON 文件内 `summary` 同名子集（total/diagnosed/skipped/failedCount/riskCounts/avgRiskScore/fromCache/l2Repos） |

> 启动横幅（`Runtime=... | LongPath=... | Git=... | NoOptionalLocks=... | Parallel=Runspace | Encoding=...`）
> 与日志同处 stdout。降级项同时写入 `meta.degradations`，机器判读请看 JSON。

---

## 3. JSON 顶层结构

```jsonc
{
  "meta": { ... },          // 本次运行的元信息
  "summary": { ... },       // 聚合统计（HTML 卡片与之一一对应）
  "repositories": [ ... ]   // 每个仓库一个对象（数组）
}
```

编码：UTF-8 **无 BOM**；数组是真数组，数字是真数字，布尔是真布尔。

### 3.1 `meta`

| 字段 | 类型 | 含义 |
|---|---|---|
| `schemaVersion` | string | 报告 schema 版本（当前 `1.0`），用于漂移检测 |
| `scriptVersion` | string | 脚本版本（当前 `1.2.0`），与 `SKILL.md` 单一来源 |
| `generatedAt` / `startedAt` | string | 生成时间 / 开始时间（`yyyy-MM-ddTHH:mm:ss`，本地时区） |
| `elapsedSec` / `diagnoseSec` | number | 总耗时 / 纯诊断耗时（秒） |
| `runtime` | object | `psVersion`、`isPwsh`、`longPaths`、`encoding`、`os` |
| `git` | object | `version`、`major`、`minor`、`noOptionalLocks` |
| `network` | object | `remoteCheckEnabled`（是否开启 D19 联网比对） |
| `roots` | string[] | 本次扫描根 |
| `excludedDirNames` | string[] | 遍历时跳过的目录名（含内置黑名单） |
| `excludedPaths` | string[] | 排除的路径前缀（含报告目录） |
| `concurrency` | number | 实际并发度 |
| `dimensionsRun` | string | `L1` 或 `L1+L2`（L2 按需） |
| `discovery` | object | `truncated`、`scannedDirs`、`maxScanDirs` |
| `degradations` | array | 降级项 `{code, detail}`，见 [runtime-degradation.md](runtime-degradation.md) |
| `outDir` / `reportDir` | string | 输出根 / 本次报告目录 |
| `cacheEnabled` | boolean | 是否启用增量缓存 |
| `skippedPaths` | array | 发现期跳过的目录 `{path, reason}`（多为权限不足） |

### 3.2 `summary`

| 字段 | 类型 | 含义 |
|---|---|---|
| `total` | number | 仓库总数 |
| `diagnosed` | number | 实际诊断数（= total − skipped） |
| `skipped` | number | 被跳过数（诊断期显式跳过） |
| `failedCount` | number | 部分失败仓库数（`status = "partial"`） |
| `riskCounts` | object | `High` / `Medium` / `Low` / `Unknown` 计数 |
| `avgRiskScore` | number | 平均风险分（保留 1 位） |
| `fromCache` | number | 命中增量缓存的仓库数 |
| `l2Repos` | number | 跑过 L2 的仓库数 |
| `skippedReasons` | array | `{reason, count}`，按数量降序 |
| `dimensionCoverage` | array | 每维度 `{id, name, phase, covered, hits, hitRatePct}`（HTML 维度表同源） |

### 3.3 `repositories[]`

| 键 | 类型 | 含义 |
|---|---|---|
| `path` | string | 仓库工作区路径（Bare 仓库为其目录） |
| `name` | string | 路径末段（仓库名） |
| `gitDir` | string/null | 权威 git 目录 |
| `repoKind` | string/null | `Normal` / `Bare` / … |
| `riskLevel` | string/null | `High` / `Medium` / `Low`（无记录时 `null`） |
| `riskScore` | number | 0–100 |
| `dimensionsRun` | string | 该仓库实际跑的维度集合：`L1` / `L1+L2` / `L1(cache)` |
| `status` | string | `ok` / `partial` / `skipped` |
| `skipped` | boolean | 是否被跳过 |
| `skipReason` | string/null | 跳过原因（如 `AccessDenied`、`git rev-parse 失败`） |
| `fromCache` | boolean | 是否来自增量缓存 |
| `elapsedMs` | number | 该仓库诊断耗时（缓存命中为 0） |
| `dimTotal` / `dimFailCount` | number | 计划维度数 / 失败维度数 |
| `issues` | array | 结构化问题 `{code, severity, dimension, message}` |
| `warnings` | string[] | 人类可读告警（已去重） |
| `errors` | string[] | 维度级错误 |
| `dimensions` | object | 维度视图，键为 `D1`…`D24`；每项 `{id, name, phase, ran, fields, issues}` |
| `fields` | object | **全部 91 个诊断字段**（原生类型，见 §4） |

`dimensions[].ran` 是**三态语义的关键**：`ran=false` 表示该维度本次未运行，
其 `fields` 只是默认占位值（`0` / `null` / `false`），**不得解释为“已检查且正常”**。

---

## 4. 字段字典（`repositories[].fields`）

类型约定：`int` / `long` / `double` / `bool` / `string` / `string[]`。
“三态”列：`—` 表示无特殊三态；`null=未运行` 表示该字段所属维度没跑时为空。

### 4.1 通用字段

| 字段 | 类型 | 含义 | 三态 |
|---|---|---|---|
| `RepoPath` / `RepoRoot` | string | 工作区路径（两者同值，保留历史） | — |
| `GitDir` | string | git 目录 | `null`=未解析出 |
| `RepoKind` | string | 仓库类型 | — |
| `RiskLevel` | string | 风险等级 | `null`=未评分（跳过） |
| `RiskScore` | int | 风险分 0–100 | 跳过仓库为 0 |
| `DimensionsRun` | string | 运行的维度集合 | — |
| `FromCache` | bool | 是否缓存命中 | — |
| `ElapsedMs` | long | 耗时 | 缓存命中为 0 |
| `Skipped` | bool | 是否跳过 | — |
| `SkipReason` | string | 跳过原因 | `null`=未跳过 |
| `Errors` | string[] | 维度级错误 | 空数组=无错误 |
| `Warnings` | string[] | 告警 | 空数组=无告警 |
| `DimFailCount` / `DimTotal` | int | 失败/计划维度数 | — |

### 4.2 维度字段

| 维度 | 字段 | 类型 | 含义 |
|---|---|---|---|
| D1 | `LastCommitUnix` | long | 最近提交 Unix 时间戳 |
| | `LastCommitDate` | string | ISO 时间 |
| | `DaysSinceLastCommit` | int | 距今天数 |
| | `ActivityStatus` | string | `Active` / `Stale` / `Zombie` / `Empty` |
| D2 | `DirtyStatus` | string | `Clean` / `Dirty` / `Unknown` |
| | `DirtyFileCount` / `UntrackedCount` / `StashCount` | int | 变更 / 未跟踪 / stash 数 |
| D3 | `BranchCount` | int | 本地分支数 |
| | `DanglingBranchCount` / `DanglingBranches` | int / string[] | 上游 gone 的分支 |
| | `BranchesNoUpstream` | string[] | 无上游分支 |
| | `MergedBranchCount` / `MergedButNotDeleted` | int / string[] | 已合并未删除（L2 填充） |
| D4 | `SyncStatus` | string | `InSync` / `NeedsPush` / `NeedsPull` / `Diverged` / `NoUpstream` / `Unknown` |
| | `BranchesAhead` / `BranchesBehind` | int | 领先 / 落后提交数（全分支汇总） |
| | `SyncDetail` | string[] | 明细 |
| D5 | `LooseObjects` / `InPack` / `PackCount` | int | 对象库统计 |
| | `SizePackMB` / `GarbageMB` | double | pack 体积 / 垃圾体积（MB） |
| | `PrunePackable` | int | 可 prune 的对象数 |
| | `FsckStatus` | string | `Ok` / `Issues` / `Failed` / `Timeout`（L2） |
| | `FsckIssues` | string[] | fsck 明细（L2） |
| D6 | `LargeBlobCount` | int | 历史大文件数（L2） |
| | `MaxBlobBytes` | long | 最大 blob 字节数（L2） |
| | `TopLargeBlobs` | string[] | Top N（L2） |
| D7 | `SecretFindingCount` | int | 工作区命中数 |
| | `SecretFindings` | string[] | `规则=前4***后4@路径`（无明文） |
| D8 | `HotspotTopFiles` | string[] | 热点文件 `path(次数)` |
| | `HotspotScore` | int | 最高变更次数 |
| D9 | `HasReadme` / `HasLicense` / `HasGitignore` | bool | 根目录是否存在 |
| | `HygieneScore` | int | 0–3 |
| D10 | `LFSTrackedCount` | int | LFS 跟踪文件数 |
| | `LFSStatus` | string | LFS 状态 |
| | `LFSMissing` | string[] | 缺失的 LFS 对象 |
| | `SubmoduleCount` / `SubmoduleIssues` | int / string[] | 子模块数与问题 |
| D11 | `Detached` | bool | 游离 HEAD |
| | `WorktreeCount` / `Worktrees` | int / string[] | 关联工作树 |
| D12 | `IsShallow` / `IsPromisor` | bool | 浅克隆 / 部分克隆 |
| | `PartialCloneFilter` | string | promisor filter |
| | `CloneCompleteness` | string | `Complete` / `Shallow` / `Partial` |
| D13 | `ReplaceRefCount` | int | replace-refs 数 |
| | `HasGrafts` / `HasCommitGraph` | bool | grafts / commit-graph |
| D14 | `HasAlternates` | bool | 对象库 alternates |
| | `AlternatesTarget` | string | alternates 目标 |
| D15 | `ReflogCount` | int | reflog 条数 |
| | `GcAuto` / `GcAutoDelta` | string | git config 值 |
| | `ReflogBloat` | string | `Yes` 或 `null` |
| D16 | `HookCount` / `HooksPath` | int / string | 自定义 hooks 数与路径 |
| | `HookIssues` | string[] | hooks 明细 |
| D17 | `ConfigLayerCount` | int | 解析到的配置键值对总数（命名历史遗留） |
| | `ConfigConflicts` | string[] | 分层冲突的键 |
| D18 | `RemoteCount` | int | 远程数 |
| | `RemoteUrls` | string[] | 远程 URL（凭据已脱敏） |
| | `RemoteUrlIssues` | string[] | 问题（内联凭据等） |
| D19 | `DefaultBranchDrift` | string | `NotChecked` / `NoRemoteHead` / `InSync` / `Drifted(...)` / `RemoteUnreachable` / `RemoteTimeout` |
| | `RemoteHeadTarget` | string | 远程 HEAD 指向 |
| D20 | `TagCount` / `AnnotatedTagCount` / `LightweightTagCount` | int | 标签统计 |
| D21 | `LFSPointerIssues` | string[] | LFS 指针异常（L2） |
| D22 | `SubmoduleUninitialized` / `SubmoduleDrifted` | int | 未初始化 / 漂移子模块 |
| D23 | `ConfigSecretFindings` | string[] | 配置中的凭据（已脱敏） |
| D24 | `IndexLockPresent` | bool | 是否存在 `index.lock` |

### 4.3 三态判定速查

| 你看到的 | 含义 | 不能推出 |
|---|---|---|
| 字段为 `null` 且 `dimensions[].ran=false` | 该维度未运行（L1/L2 决定） | “检查过且正常” |
| 数组字段为 `[]` | 维度运行了，但无命中 | — |
| `status="skipped"` + `skipReason` | 仓库被整体跳过 | 健康 |
| `status="partial"` | 部分维度失败（见 `errors`） | 完整结论 |
| `dimensions[].ran=true` 且值为 0/`[]` | 确实检查过且无问题 | — |

---

## 5. `issues[]` 代码表

`issues[]` 是从字段派生的**结构化问题清单**（不改变诊断结论），
`severity` 取 `high` / `medium` / `low` / `info`。

| code | 维度 | severity | 触发字段 |
|---|---|---|---|
| `ZOMBIE_REPO` / `STALE_REPO` | D1 | high / medium | `ActivityStatus` |
| `DIRTY_WORKTREE` / `STASH_BLOAT` | D2 | info / medium | `DirtyStatus` / `StashCount` |
| `DANGLING_BRANCHES` / `MERGED_BRANCHES_NOT_DELETED` / `MANY_BRANCHES_WITHOUT_UPSTREAM` | D3 | medium / info / medium | D3 字段 |
| `SYNC_DIVERGED` / `SYNC_BEHIND_FAR` | D4 | medium | `SyncStatus` / `BranchesBehind` |
| `FSCK_FAILED` / `FSCK_TIMEOUT` | D5 | high / medium | `FsckStatus` |
| `LARGE_BLOBS` | D6 | medium | `LargeBlobCount` |
| `SECRET_IN_WORKTREE` | D7 | high | `SecretFindingCount` |
| `MISSING_LICENSE` | D9 | info | `HasLicense` |
| `LFS_MISSING` | D10 | medium | `LFSMissing` |
| `DETACHED_HEAD` | D11 | medium | `Detached` |
| `SHALLOW_CLONE` / `PARTIAL_CLONE` | D12 | info | `IsShallow` / `IsPromisor` |
| `REPLACE_REFS` | D13 | medium | `ReplaceRefCount` / `HasGrafts` |
| `OBJECT_ALTERNATES` | D14 | info | `HasAlternates` |
| `REFLOG_BLOAT` | D15 | info | `ReflogCount` |
| `HOOKS_ANOMALY` | D16 | info | `HookCount` |
| `CONFIG_LAYER_CONFLICT` | D17 | medium | `ConfigConflicts` |
| `REMOTE_CREDENTIALS` | D18 | high | `RemoteUrlIssues` 含“内联凭据” |
| `DEFAULT_BRANCH_DRIFT` | D19 | low | `DefaultBranchDrift` |
| `LFS_POINTER_ISSUES` | D21 | medium | `LFSPointerIssues` |
| `SUBMODULE_NOT_INITIALIZED` / `SUBMODULE_DRIFTED` | D22 | medium | D22 计数 |
| `SECRET_IN_CONFIG` | D23 | high | `ConfigSecretFindings` |
| `INDEX_LOCK` | D24 | medium | `IndexLockPresent` |

---

## 6. HTML 报告

`summary.html` 与 JSON **同源渲染**（同一个模型对象）：卡片数字（总数/高/中/低/跳过/
部分失败/缓存/平均分）、维度覆盖表、高风险明细、全量概览、跳过清单全部来自 `summary`
与 `repositories`。若两者数字不一致，属于缺陷。

HTML 仅用于人类浏览，不承诺机器可解析；机器一律读 `report.json`。
