# 退出码、stdout 契约与 JSON 字段字典

本文是脚本返回信息的**唯一权威说明**。文档写什么，脚本就是什么；两者不一致时以脚本为准并提单修正。

版本对应：诊断脚本 `2.0.0` / JSON `meta.schemaVersion = "1.0"` / 清理编排器 `2.0.0`。

---

## 1. 诊断链路退出码

| 退出码 | 触发条件（脚本中的实际判定点） | 报告是否有效 |
|---|---|---|
| `0` | 扫描流程走完（**与是否发现高风险无关**） | 有效（可能是"部分可用"，见 `summary.failedCount`） |
| `1` | 参数校验失败（如 `-Format Csv` 被 `ValidateSet` 拒）、所有扫描根都不可访问 | **无效**：不会产出可用报告 |
| `2` | 触发熔断（连续 `-CircuitBreakerThreshold` 个仓库全部维度失败），或所有仓库的全部维度都失败 | 有文件但结论不可信 |

### 三条必须记住的契约

1. **发现高危不改变退出码。** `riskLevel=High` 只体现在 `summary.riskCounts` 与
   `repositories[].riskLevel`。只判 `exitCode` 等于没看风险。
2. **部分仓库失败，退出码仍是 `0`。** 此时 `status = "partial"`、`summary.failedCount > 0`，
   这些仓库的字段可能为空/默认值，结论按"部分可用"处理。
3. **shim 原样透传退出码。** `scripts/git-health.ps1` 用 `$LASTEXITCODE` 回传，
   重入 pwsh 时也不吞不改。

---

## 2. 清理链路退出码

| 退出码 | 触发条件 | 含义 |
|---|---|---|
| `0` | 全部动作 `committed` 或 `noop` | 完整成功 |
| `1` | 计划文件非法 / 参数错 / 契约不完整组件加载失败 / 无任何可执行动作 | 调用方式错误，不产出有效结果 |
| `2` | 存在 `failed` / `compensated` / `manual_required` | **部分完成**，细节读 `apply-result.json` |
| `3` | git 缺失、journal 无法写、隔离区无法创建、熔断触发 | 致命，未真正执行 |

**共同约定**：与诊断侧一致，"发现高危"从不改变退出码；判风险必须读 JSON。

熔断（`-CircuitBreakerThreshold`，默认 5）只针对"连续 N 个仓库失败且 `error.code`
属环境类（`EACCES`/`ENOENT`/`ETIMEDOUT`/`GIT_FAIL`/`LOCKED`）"，触发即停止调度。

---

## 3. stdout 契约

**stdout 前面全部是给人看的日志（横幅、进度、告警、路径），最后一行固定是一行压缩 JSON 摘要。**

> 顺序硬约束：所有人类可读输出（含 `[ERROR]` 说明与 `RUN_END`）都必须**先于**摘要行。
> 早期实现把错误说明写在摘要之后，导致退出码 2 时"末行是 JSON"的契约被打破。已修正。

### 诊断摘要行

```json
{"format":"Both","jsonPath":"...\\report.json","htmlPath":"...\\report.html","exitCode":0,"exitCodeReason":"ok","summary":{"total":42,"diagnosed":40,"skipped":2,"failedCount":1,"riskCounts":{"High":2,"Medium":5,"Low":33,"Unknown":0},"avgRiskScore":18.3,"fromCache":0,"l2Repos":2}}
```

| 键 | 含义 |
|---|---|
| `format` | `Json` / `Html` / `Both`（`-WhatIf` 时为 `WhatIf`） |
| `jsonPath` | `report.json` 绝对路径；未产出为 `null` |
| `htmlPath` | `report.html` 绝对路径；未产出为 `null`（HTML 是 best-effort，不影响退出码） |
| `exitCode` | 脚本最终退出码 |
| `exitCodeReason` | `ok` / `circuit-breaker` / `all-dimensions-failed` / `whatif` |
| `summary` | 与 JSON 文件内 `summary` 同名子集 |

### 清理摘要行

```json
{"mode":"apply","runId":"20261126-201054","applyResult":"...\\apply-result-xxx.json","planFile":"...\\plan-xxx.json","exitCode":0,"summary":{"repos":4,"actions":5,"committed":5,"noop":0,"failed":0,"compensated":0,"manualRequired":0}}
```

---

## 4. 诊断 JSON 顶层结构

```jsonc
{
  "meta": { ... },              // 本次运行的元信息
  "summary": { ... },           // 聚合统计（HTML 卡片与之一一对应）
  "repositories": [ ... ],      // 每个仓库一个对象（数组）
  "dimensionLegend": [ ... ],   // 维度语义图例（agent 不必读源码）
  "skipped": [ ... ]            // 跳过项（同时独立落盘 skipped.json）
}
```

编码：UTF-8 **无 BOM**（JSON 规范）；数组是真数组，数字是真数字，布尔是真布尔。

### 4.1 `meta`

| 字段 | 类型 | 含义 |
|---|---|---|
| `schemaVersion` | string | 报告 schema 版本（当前 `1.0`），用于漂移检测 |
| `scriptVersion` | string | 脚本版本（当前 `2.0.0`），与 `SKILL.md` 单一来源 |
| `generatedAt` / `startedAt` | string | 生成时间 / 开始时间（`yyyy-MM-ddTHH:mm:ss`，本地时区） |
| `elapsedSec` / `diagnoseSec` | number | 总耗时 / 纯诊断耗时（秒） |
| `runtime` | object | `psVersion`、`isPwsh`、`longPaths`、`encoding`、`os` |
| `git` | object | `version`、`major`、`minor`、`noOptionalLocks` |
| `network` | object | `remoteCheckEnabled`（是否开启 D19 联网比对） |
| `roots` | string[] | 本次扫描根 |
| `excludedDirNames` | string[] | 遍历时跳过的目录名（含内置黑名单） |
| `excludedPaths` | string[] | **实际生效**的排除前缀（含报告目录与日志目录） |
| `logDir` | string/null | 本次日志目录（未启用为 `null`） |
| `logFile` | string/null | 本次日志文件绝对路径 |
| `logDegraded` | boolean | 日志是否发生降级（包内不可写 → TEMP） |
| `concurrency` | number | 实际并发度 |
| `dimensionsRun` | string | `L1` 或 `L1+L2` |
| `discovery` | object | `truncated`、`scannedDirs`、`maxScanDirs` |
| `degradations` | array | 降级项 `{code, detail}`，见 [runtime-degradation.md](runtime-degradation.md) |
| `outDir` / `reportDir` | string | 输出根 / 本次报告目录 |
| `cacheEnabled` | boolean | 是否启用增量缓存 |
| `skippedPaths` | array | 发现期跳过的目录 `{path, reason}`（多为权限不足） |
| `truncated` | boolean/null | `-MaxJsonBytes` 超限时置 `true` 并分片 |
| `jsonShards` | array/null | 分片索引 `{file, count, bytes}` |

### 4.2 `summary`

| 字段 | 类型 | 含义 |
|---|---|---|
| `total` | number | 仓库总数 |
| `diagnosed` | number | 实际诊断数（= total − skipped） |
| `skipped` | number | 被跳过数 |
| `failedCount` | number | 部分失败仓库数（`status = "partial"`） |
| `riskCounts` | object | `High` / `Medium` / `Low` / `Unknown` 计数 |
| `avgRiskScore` | number | 平均风险分（保留 1 位） |
| `fromCache` | number | 命中增量缓存的仓库数 |
| `l2Repos` | number | 跑过 L2 的仓库数 |
| `skippedReasons` | array | `{reason, count}`，按数量降序 |
| `dimensionCoverage` | array | 每维度 `{id, name, phase, covered, hits, hitRatePct}`（HTML 维度条同源） |

### 4.3 `repositories[]`

| 键 | 类型 | 含义 |
|---|---|---|
| `path` | string | 仓库工作区路径（Bare 仓库为其目录） |
| `name` | string | 路径末段（仓库名） |
| `gitDir` | string/null | 权威 git 目录 |
| `repoKind` | string/null | `Normal` / `Bare` / `Worktree` / `Submodule` |
| `riskLevel` | string/null | `High` / `Medium` / `Low`（无记录时 `null`） |
| `riskScore` | number | 0–100 |
| `dimensionsRun` | string | `L1` / `L1+L2` / `L1(cache)` |
| `dimensionsRunIds` | string[] | **显式**维度 ID 列表，如 `["D1","D2",...]` |
| `status` | string | `ok` / `partial` / `skipped` |
| `skipped` | boolean | 是否被跳过 |
| `skipReason` | string/null | 跳过原因 |
| `fromCache` | boolean | 是否来自增量缓存 |
| `elapsedMs` | number | 该仓库诊断耗时（缓存命中为 0） |
| `dimTotal` / `dimFailCount` | number | 计划维度数 / 失败维度数 |
| `issues` | array | 结构化问题 `{code, severity, dimension, message}` |
| `warnings` | string[] | 人类可读告警（已去重） |
| `errors` | string[] | 维度级错误 |
| `dimensions` | object | 维度视图，键为 `D1`…`D24`；每项 `{id, name, phase, ran, fields, issues}` |
| `fields` | object | **全部诊断字段**（原生类型，见 §5） |

### 4.4 三态语义（本文件最重要的一节）

`dimensions[].ran` 是**三态语义的关键**：

| 你看到的 | 含义 | 不能推出 |
|---|---|---|
| `dimensionsRunIds` 不含该维度 | 该维度**未运行**（L1/L2 决定） | "检查过且正常" |
| 字段为 `null` 且维度未运行 | 未运行（**不是**"无问题"） | 健康 |
| 数组字段为 `[]` | 维度运行了，但无命中 | — |
| `status="skipped"` + `skipReason` | 仓库被整体跳过 | 健康 |
| `status="partial"` | 部分维度失败（见 `errors`） | 完整结论 |
| `dimensions[].ran=true` 且值为 0/`[]` | 确实检查过且无问题 | — |

**未运行维度的字段一律被置为 `null`**（在 `ConvertTo-ReportRecord` 里强制），
绝不暴露 `0`/`false`/`[]` 占位值 —— 后者会被下游误读成"已检查且正常"。
这是 2.0.0 相对旧版的关键语义收紧。

### 4.5 `dimensionLegend[]`

| 键 | 类型 | 含义 |
|---|---|---|
| `id` | string | 维度 ID（`D1`…`D24`） |
| `name` | string | 维度名称 |
| `level` | string | 运行阶段（`L1` / `L2` / `L1+L2`） |
| `badWhen` | string | **什么情况算异常**（自然语言，来自 `$Script:DimensionBadWhen`） |

这张表是维度语义的单一来源：agent 读它即可，不必回去读脚本源码；HTML 的维度图例也从这里取。

### 4.6 `skipped[]` 与 `skipped.json`

`skipped[]` 每项 `{path, reason, kind}`。同时独立落盘为 `skipped.json`：

```json
{ "schemaVersion":"1.0", "generatedAt":"...", "scriptVersion":"2.0.0",
  "total": 2, "skipped": [ {"path":"...","reason":"AccessDenied","kind":"Normal"} ] }
```

为什么独立一份：agent 常常只想看"哪些被跳过了"，不该为几条记录加载整个 `report.json`。

---

## 5. 字段字典（`repositories[].fields`）

类型约定：`int` / `long` / `double` / `bool` / `string` / `string[]`。
"三态"列：`—` 表示无特殊三态；`null=未运行` 表示该字段所属维度没跑时为空。

### 5.1 通用字段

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

### 5.2 维度字段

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
| | `FsckStatus` | string | `Ok` / `Issues` / `Failed` / `Timeout` / `NotRun`（L2） |
| | `FsckIssues` | string[] | fsck 明细（L2） |
| D6 | `LargeBlobCount` | int | 历史大文件数（L2；未跑 L2 时 `null`） |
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

---

## 6. `issues[]` 代码表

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
| `REMOTE_CREDENTIALS` | D18 | high | `RemoteUrlIssues` 含"内联凭据" |
| `DEFAULT_BRANCH_DRIFT` | D19 | low | `DefaultBranchDrift` |
| `LFS_POINTER_ISSUES` | D21 | medium | `LFSPointerIssues` |
| `SUBMODULE_NOT_INITIALIZED` / `SUBMODULE_DRIFTED` | D22 | medium | D22 计数 |
| `SECRET_IN_CONFIG` | D23 | high | `ConfigSecretFindings` |
| `INDEX_LOCK` | D24 | medium | `IndexLockPresent` |

---

## 7. 日志契约（G1）

| 项 | 约定 |
|---|---|
| 文件命名 | `audit-<yyyyMMdd-HHmmss>-p<PID>.log`（诊断）/ `apply-*.log`（清理执行）/ `plan-*.log`（清理计划） |
| 行格式 | `<ISO8601+08:00> [LEVEL] [scope] message` |
| 级别 | `Off` / `Error` / `Warn` / `Info` / `Debug`（`Debug` 默认沉默） |
| 必有行 | 每个 run 必写 `RUN_START ...` 与 `RUN_END exit=<code> ...`，即使一次告警都没有 |
| 脱敏 | 写文件前一律过 `Protect-UrlCredential` + `ConvertTo-MaskedText`；日志不含 ≥16 字符明文密钥 |
| 轮转 | 单文件超 `-MaxLogMB`（默认 20）轮转为 `.1`/`.2`/`.3`；`-KeepLogs`（默认 20）控制保留 run 数 |
| 降级 | 包内 `logs/` 不可写 → `%TEMP%\GitHealth\logs\`，控制台 WARN 一次，`meta.logDegraded=true` |
| 自我排除 | 日志目录加入发现阶段的剪枝前缀，否则下次扫描把日志当内容 |

---

## 8. 清理产物契约（G2/G3）

| 文件 | 内容 | 何时产出 |
|---|---|---|
| `plan-<runId>.json` | `{schemaVersion, generatedAt, sourceResults, policy, batches[], rejected[], totals}` | 每次 plan |
| `apply-result-<runId>.json` | `{schemaVersion, runId, planDigest, summary, repos[], rollback, quarantine, crashRecovery[]}` | `-Apply` |
| `journal-<runId>.jsonl` | 追加式事件日志，**禁止改写已有行** | `-Apply` |
| `rollback-<runId>.ps1` | 一键回滚脚本 | `-Apply` |
| `quarantine/<runId>/manifest.json` | `{schemaVersion, runId, createdAt, retentionDays, expiresAt, items[]}` | 有文件入隔离区时 |

`plan.batches[].actions[]` 每项：`{actionId, repo, repoId, taskId, tier, commands[], before{}, expected, undoable, note, riskBefore, riskAfter, requiresHuman}`

`apply-result.repos[].actions[]` 每项：`{actionId, taskId, state, before, after, commands[], undoCommands[], error{}, manualSteps[]}`

`state` 取值：`committed` / `noop` / `skipped_locked` / `skipped_capability` /
`skipped_after_failure` / `drift` / `compensated` / `manual_required` / `failed`。

`error.code` 取值：`EACCES` / `ENOENT` / `ETIMEDOUT` / `GIT_FAIL` / `LOCKED` /
`DRIFT` / `CAPABILITY` / `COMPENSATE_FAIL`。

---

## 9. HTML 报告结构

`report.html` 由 `render/render_report.py` 读取**报告目录内的机器面文件**渲染（不再由 PS 拼 HTML）。
区块结构见 SKILL.md 的「人面报告」章节；此处只列 agent 需要知道的契约：

| 区 | 内容 |
|---|---|
| **A 概览带** | 6 张 KPI 卡（带 `data-kpi` 标识，供同源断言机判）；发现截断在 A 区用醒目横幅提示 |
| **B 维度与分布** | 24 条维度小倍数命中条、风险分布 100% 堆叠条、仓库×维度热力矩阵（✓/✕/–） |
| **C 明细表** | sticky 表头、`<th scope>`、tabular-nums、`<details>` 折叠全文、纯 CSS 筛选 |
| **D 元信息** | runtime / longPath / git 版本 / 并发 / 发现是否截断 / 缓存命中 / 未运行维度 / 降级说明 / 口径声明 |

若 HTML 与 JSON 数字不一致，属于缺陷。HTML 仅用于人类浏览，不承诺机器可解析；
机器一律读 `report.json`。
