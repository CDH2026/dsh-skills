---
name: dsh-git-health
description: 只读诊断 Windows 本机全部 Git 仓库的健康度（D1–D24）并可选地执行可回滚清理。诊断产出机器可读 JSON（report.json + skipped.json）与人类 HTML 报告；清理走 plan→apply→rollback 三阶段，Saga 式仓库级事务、隔离区兜底、单仓失败只脏一个。Use when the user asks for 仓库体检 / Git 健康检查 / 全盘扫描 Git / 僵尸仓库 / 悬置分支 / 待清理仓库 / 清理 Git 分支 / 清 index.lock / 隔离可疑 hooks / 移除 URL 凭据 / git health / repo health / repo audit / repo cleanup.
license: MIT
metadata:
  version: "2.0.0"
---

# DSH Git Health

两条**进程级隔离**的链路，三个**物理分离**的面：

| 面 | 谁读 | 是什么 |
|---|---|---|
| **机器面** | agent | `report.json`、`skipped.json`、`cleanup-plan.json`、`apply-result.json`、`journal.jsonl`、`*.log` |
| **渲染桥** | 两边都不读 | `render/`：PS 适配器 + Python 渲染器（唯一跨界点） |
| **人面** | **人** | `report.html`（单文件、离线可开、零 JS、零外部请求） |

| 链路 | 入口 | 性质 | 产物 |
|---|---|---|---|
| 诊断 | `scripts/git-health.ps1` | **只读**探针 | `report.json` + `skipped.json` + `report.html` + `audit-*.log` |
| 清理 | `scripts/git-clean.ps1` | 可写事务 | `plan-<runId>.json` + `apply-result-<runId>.json` + `journal-<runId>.jsonl` + `rollback-<runId>.ps1` + `apply-*.log` |

**唯一接口**是诊断产出的 `report.json`。清理器不调用诊断内核，诊断内核不 import 清理组件。

一句话边界：诊断**不动任何仓库**；清理**只动本地 `.git`**，永不 push、永不删用户工作区。

### HTML 与退出码的关系（调用方必读）

`report.html` 是 **best-effort 附加产物**，**不占用退出码位**：

- HTML 生成失败（无 Python / 模板坏了 / 超时）**不会**让诊断或清理变成非 0；
- 失败事实写进 `report.json` 的 `meta.htmlReport`（`status` / `reason` / `reasonDetail`），
  并在下一份报告的环境横幅里显式显示；
- 只有显式传 `-RequireHtml`（CI / 归档场景）才把渲染失败升级为退出码 1；
- 纯 JSON 模式（`-NoHtml`）是**受支持形态**，不是退化。

## 何时调用 / 何时不调用

**诊断**：用户想摸清机器上有多少 Git 仓库、哪些长期没动、哪些分支悬空、哪些仓库脏、
哪些藏了密钥、哪些 `.git` 可能坏了。

**清理**：用户在看过诊断结果后，要求清掉具体几类问题（悬置分支、陈旧 `index.lock`、
可疑 hooks、URL 内联凭据等）。

**不调用**：
- 只想看**单个**仓库的 `git status` / 日志 —— 直接跑 git 命令更省事。
- 需要**历史重写**（`filter-repo`）、删整个仓库目录 —— 属 T3 之外，本 skill 不做。
- 非 Windows 环境 —— 脚本按 Windows（PowerShell + Git for Windows）设计与验收。

## 先决条件

- Windows + PowerShell（推荐 `pwsh` 7；5.1 可用但降级，见 [runtime-degradation.md](references/runtime-degradation.md)）
- 本机 `git` 在 PATH 中
- 无需管理员权限；无权限目录记入跳过清单，**绝不提权**

## 诊断：调用范式（默认参数即最安全值）

```powershell
$S = "$env:USERPROFILE\.dsh\skills\dsh-git-health"

# 1) 全盘扫描（默认就出 JSON + HTML；agent 建议加 -Quiet）
pwsh -NoProfile -File "$S\scripts\git-health.ps1" -Quiet

# 2) 指定路径 + 强制 L2 深度检查 + 指定输出目录
pwsh -NoProfile -File "$S\scripts\git-health.ps1" -ScanPath D:\Work -L2 -OutDir D:\Reports -Quiet

# 3) 只要快 / 只要机器面：关按需 L2、关 HTML、关缓存
pwsh -NoProfile -File "$S\scripts\git-health.ps1" -ScanPath D:\Work -NoL2OnHighRisk -NoHtml -NoCache -Quiet
```

默认值：`-Format Both`（JSON + HTML）、`-ScanPath` 空则枚举本地物理磁盘、L1（轻量）、
`-L2OnHighRisk` 开启（仅对高风险仓库补跑 L2）、不联网（`-CheckRemoteHead` 关闭）、
产物落 skill 包内 `runtime/reports/<时间戳>/`、日志落 `runtime/logs/`（包只读时整体降级
`%LOCALAPPDATA%\GitHealth\runtime\`）、并发 `min(4, CPU 核数)`、增量缓存开启。

### 三面模型相关参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `-Html` | **开** | 生成人面 `report.html` |
| `-NoHtml` | 关 | 显式跳过渲染；JSON 记 `status=skipped, reason=user-disabled` |
| `-RequireHtml` | 关 | 渲染失败升级为退出码 1（仅 CI 用） |
| `-Python <path>` | 自动探测 | 指定解释器，绕过探测（容器 / CI 用） |
| `-Format` | `Both` | `Json` / `Html` / `Both` / `All`（`All` 是 `Both` 的兼容别名） |

### 日志与屏幕参数（DB-3 输出隔离）

| 参数 | 默认 | 说明 |
|---|---|---|
| `-LogDir` | `runtime/logs/` | 显式目录；不可写时**报错不静默换地方** |
| `-LogFile <path>` | 空=自动命名 | 显式文件路径；非空则**必定**落盘 |
| `-NoLogFile` / `-NoLog` | 关 | 关闭落盘（HTML 日志面板会显示「日志未落盘」） |
| `-LogVerbose` | 关 | 把 `Debug` 级写入日志文件（默认不写，控制体积） |
| `-LogLevel` | `Info` | `Off`/`Error`/`Warn`/`Info`/`Debug` |
| `-Quiet` | 关 | 控制台只保留计数型摘要行与错误（**agent 默认应加**） |
| `-MaxLogMB` | 20 | 单文件上限，超出轮转为 `.1`/`.2`/`.3` |
| `-KeepLogs` | 20 | 同类日志保留 run 数 |

**屏幕输出契约（R-1 / R-2）**：控制台只有三类行 —— 计数型摘要（`完成: 扫描 N / 成功 N …`）、
启动横幅、错误提示。**逐仓库 / 逐维度 / 逐分支 / 逐动作的明细一律不上屏**，它们只进
JSON 与 `*.log`，再由 HTML 呈现。`-Quiet` 下 stdout 非空行 ≤12。
`-Quiet` 只压 Banner，不影响错误行与最终那行 JSON 摘要。

日志行格式 `<ISO8601+08:00> [LEVEL] [scope] message`，全部经脱敏处理（脱敏发生在**写入前**）。
每个 run 必写 `RUN_START` 与 `RUN_END exit=<code> ...`，即使一次告警都没有。

### 日志级别 sink 路由表（实现即合规，调用方不需要配置）

| Level | 控制台 | `*.log` | HTML 日志面板 | 计入 summary |
|---|---|---|---|---|
| `Fatal` | 是（stderr） | 是 | 是，默认展开 | 是 |
| `Error` | 是（stderr） | 是 | 是，默认展开 | 是 |
| `Warn` | **否**（仅计数） | 是 | 是，默认展开 | 是 |
| `Info` | **否** | 是 | 是，默认折叠 | 否 |
| `Debug` | 否（仅 `-Verbose` 透传） | 是（需 `-LogVerbose`） | 是，默认折叠 | 否 |

## 退出码（两条链路必须分清）

### 诊断

| 码 | 含义 | Agent 处置 |
|---|---|---|
| `0` | 扫描**跑完**了 | 只代表没崩。**发现高危不会改变退出码**，必须读 JSON |
| `1` | 参数/前置失败（扫描根全不存在、参数非法、Git 缺失） | 修正参数重试；不会产出有效报告 |
| `2` | 熔断或全线失败 | 结果不可信，检查 Git 环境；看 `summary.failedCount` |

### 清理

| 码 | 含义 |
|---|---|
| `0` | 全部动作 `committed` 或 `noop` |
| `1` | 计划文件非法 / 参数错 / 契约不完整 / 无任何可执行动作 |
| `2` | **部分完成**：存在 `failed`/`compensated`/`manual_required`（细节读 `apply-result.json`） |
| `3` | 致命：git 缺失、journal 无法写、隔离区无法创建、熔断触发 |

**两条链路的共同硬约定**：发现高危 ≠ 非 0。判风险读 JSON，不读退出码。

完整契约（stdout 末行 JSON、字段字典、三态语义）见
[exit-codes-and-output-contract.md](references/exit-codes-and-output-contract.md)。

## 如何消费 JSON（Agent 必读）

诊断报告默认路径：`<skill>/runtime/reports/<yyyyMMdd-HHmmss>/report.json`
（包内 runtime 不可写时降级 `%LOCALAPPDATA%\GitHealth\runtime\reports\`，并置 `meta.locationDegraded=true`）。

最稳的取路径方式：**解析 stdout 最后一行**（固定一行压缩 JSON 摘要）：

```text
{"format":"Both","jsonPath":"...\\report.json","htmlPath":"...\\report.html","exitCode":0,"exitCodeReason":"ok","summary":{...}}
```

然后按字段路径取值：

- 全局风险面：`summary.riskCounts.High / .Medium / .Low`、`summary.total`、`summary.skipped`
- 结果是否可信：`summary.failedCount`（>0 表示部分仓库失败）、`meta.degradations`
- 高危清单：`repositories[] | where riskLevel == "High" | sort riskScore desc`
- 每个仓库的结构化问题：`repositories[].issues[]`（`code / severity / dimension / message`）
- 逐维度明细：`repositories[].dimensions["D7"].fields` + `.issues`
- **哪些维度真跑了**：`repositories[].dimensionsRunIds`（显式 ID 列表）
- 完整平铺字段：`repositories[].fields`（原生类型）
- 维度语义图例：`dimensionLegend[]`（`id / name / level / badWhen`）—— 不必读源码
- 跳过项：独立的 `skipped.json`
- **人面报告状态**：`meta.htmlReport`（`status` ∈ `ok|skipped|failed`、`reason` 枚举、
  `interpreter`、`engine`、`durationMs`、`templateFingerprint`）
- 产物落点是否降级：`meta.locationDegraded`、`meta.runtimeDir`、`meta.logDisabled`

### 三态语义（最容易误判的地方）

| 你看到的 | 含义 | 不能推出 |
|---|---|---|
| `dimensionsRunIds` 不含该维度 | 该维度**未运行** | "检查过且正常" |
| 字段为 `null` 且维度未运行 | 未运行（不是"无问题"） | 健康 |
| 数组字段为 `[]` | 维度运行了，但无命中 | — |
| `status="skipped"` + `skipReason` | 仓库被整体跳过 | 健康 |
| `status="partial"` | 部分维度失败 | 完整结论 |

**未运行维度的字段一律为 `null`**，绝不暴露 `0`/`false` 占位值 —— 那会被误读成"已检查且正常"。

## 人面报告：`report.html` 如何工作

### 一条设计原则

**先给结论，再给证据；能画图就不列表；细节默认收起。**

页面回答三个问题就够：**要不要我处理 / 处理了什么 / 还有什么风险**。
读完摘要带（不需要滚动）就应该能答出这三问。

### 页面自上而下

| 层 | 内容 | 默认 |
|---|---|---|
| **摘要带** | 一句话总体判断 + 6 张数字卡 + 扫描根目录 + 状态行 | 展开 |
| **待办** | 需要你处理的事项（最多 5 条，超出只给计数） | 展开，**永不折叠** |
| **风险构成** | 环形图（中心放仓库总数） | 展开 |
| **维度命中** | 横向条形图（只画有命中的维度，条长 = 命中占比） | 展开 |
| **执行结果构成** | 环形图（中心放已生效数） | 展开 |
| **仓库问题数** | 横向条形图（问题最多的在前） | 折叠 |
| **环境提示** | 能力受限项 + 建议动作 | 有才显示 |
| **仓库明细** | 表格，逐仓库展开问题清单 | 折叠 |
| **清理计划** | 单表，按风险等级分组 | 折叠 |
| **执行结果明细** | 单表，逐项结果与人工步骤 | 折叠 |
| **日志** | 级别分段条 + 同类异常聚合表 | 折叠 |
| **未检查项** | 表格 | 折叠 |

### 四条硬规则（都可由机器验收）

1. **结论先行**：区块标题本身就是结论句（「9 个维度发现过问题，最集中的是配置分层冲突」），
   不是栏目名（「维度分布」）。标题写不成结论，说明这块还没想清楚要说什么。
2. **数字只在一处权威呈现**：摘要带的数字卡是唯一权威位，别处只能引用。
   同一个数字在 3 个以上区块各画一遍，判为失败。
3. **图形优先**：比较用条形，占比用环形（扇区 ≤5），构成用分段条。
   表格只用于逐项精确查找，且必须折叠。
4. **明细下沉**：逐行日志、完整路径、命令原文、before/after 快照**都不进人面**。
   它们在同目录的 JSON 与 `*.log` 里，agent 直接读文件，不需要读 HTML。

### 人面不出现的词

`committed` / `manual_required` / `apply-result` / `T1` 这类契约词，
以及「徽标=色+形+文」「黑白打印可判读」这类实现说明，
一律不进人面 —— 它们属于代码注释与 agent 文档。

用户看到的是「已提交」「需人工处理」「低风险」这样的中文状态词。

### 渲染链路（只有一条）

```
PS 适配器 render/Invoke-HtmlReport.ps1   ← skill 里唯一允许启动外部解释器的位置
        │  只传绝对路径 · --key=value 单 token · 60s 硬超时 · 异常一律降级
        ▼
Python 渲染器 render/render_report.py    ← 标准库 only，纯函数
        │  viewmodel.py（投影） → template_engine.py（Mustache 子集） → templates/*.tpl + theme.css
        ▼
report.html（单文件自包含、离线可开、零 JS）
```

### 改视觉不需要碰业务代码

```powershell
# 模板契约自检（CI 合入前跑）
python "$S\render\render_report.py" --check

# 只换模板与 CSS 重新出报告（业务代码零 diff）
python "$S\render\render_report.py" --report-dir=<报告目录> --out=<新 report.html>

# 呈现规范验收（ACC-1..ACC-12，非 0 即失败）
python "$S\tools\check_reading.py" --report-dir=<报告目录>
```

### 无障碍与离线（不变的部分）

- 状态一律 **色 + 符号 + 文字** 三重编码，灰度打印可判读；
- 正文对比度 ≥7:1、次级 ≥4.5:1、非文本图形 ≥3:1，46 组配对实算；
- 每个图形都配一张 `sr-only` 同源数据表（读屏器与黑白打印可用）；
- 真表格语义、`<html lang="zh-CN">`、零 JS、零外部请求；
- 320px 无横向滚动；`@media print` 强制浅色并展开全部折叠块。

### 没有 Python 时

- 探测顺序 `-Python` → 会话缓存 → `py` → `python` → `python3`，每个都**实跑校验**
  （退出码 0 才算可用），WindowsApps 商店存根**直接排除**；
- 全部不可用 → `meta.htmlReport.status=skipped`，
  **诊断/清理照常成功**，报告目录里只有机器面文件；
- 想强制要求人面（CI / 归档）：加 `-RequireHtml`，渲染失败即退出码 1。

## 清理：三阶段工作流

### 1) 出计划（默认，零写操作）

```powershell
pwsh -NoProfile -File "$S\scripts\git-clean.ps1" -ResultsFile <report.json 路径>
```

产出 `plan-<runId>.json`，含每个动作的 `actionId / repo / commands[] / before{} / expected / undoable`。
**plan 阶段不执行任何写操作**，可以直接给用户看。

### 2) 执行

```powershell
# 只做 T1（完全可逆）
pwsh -NoProfile -File "$S\scripts\git-clean.ps1" -ResultsFile <report.json> -Apply

# 含 T2（需快照兜底：清 index.lock、隔离 hooks、改 URL 凭据）
pwsh -NoProfile -File "$S\scripts\git-clean.ps1" -ResultsFile <report.json> -Apply -Tier T1T2

# 只跑指定组件，按给定顺序（语义同 git maintenance --task）
pwsh -NoProfile -File "$S\scripts\git-clean.ps1" -ResultsFile <report.json> -Apply -Task IndexLockRemove -Task QuarantineHooks
```

### 3) 回滚

```powershell
# 一条命令整体回滚
& "$S\scripts\rollback-<runId>.ps1"

# 或精确回滚单条
pwsh -NoProfile -File "$S\scripts\git-clean.ps1" -Rollback -RunId <id> -PlanFile <plan.json> -ActionId <actionId>
```

### 分级（Tier 是硬门禁）

| Tier | 性质 | 组件 | 默认 |
|---|---|---|---|
| **T1** | 完全可逆（记录 ref sha 即可复原） | `PruneGoneRefs`、`RemoveMergedBranches`、`ReattachDetachedHead`、`SubmoduleSync`、`LfsFetch` | `-Apply` 即执行 |
| **T2** | 需快照兜底 | `IndexLockRemove`、`QuarantineHooks`、`StashToBundle`、`RedactUrlCredential` | 需 `-Tier T1T2` |
| **T3** | 不可逆 | `GcUnreachable` | 永不自动；需 `-Tier All -ConfirmTier3 -HumanPassphrase "I_UNDERSTAND"` |

每个组件的细节见 `cleanups/docs/<TaskId>.md`。

### 清理的三条硬红线

1. **只动本地**：禁止 push、禁止 `--force`、禁止 `remote remove`。静态扫描已断言。
2. **禁止裸删**：一切删除先入隔离区（`%TEMP%\GitHealth\quarantine\<runId>\`）并写 `manifest.json`（原路径 / sha256 / repo / actionId / retentionDays）。
3. **不修改用户工作区**：只动 `.git` 内部与本地引用。工作区不干净时相关动作直接不适用。

### 清理不可逆性的用户确认话术

执行 T2/T3 前应当明确告知：

> 本次将对 N 个仓库执行 M 个动作。T1 完全可逆；T2 会先把目标移入隔离区
> （`%TEMP%\GitHealth\quarantine\<runId>\`），可用 `rollback-<runId>.ps1` 回滚；
> **T3 不可逆**，即便先做了全量 bundle 镜像，也只能从镜像重建而不能原地恢复。
> 单仓库失败会立即逆序补偿该仓库，其他仓库继续。

## 降级矩阵（先看这里，避免误读结果）

| 环境 | 影响 | 报告中的体现 |
|---|---|---|
| PS 5.1 | 不支持 >260 深路径；启动更慢 | `meta.runtime.isPwsh=false`、`meta.degradations` 含 `PS51_NO_LONGPATH` / `PS51_HOST` |
| Git < 2.15 | 不能注入 `--no-optional-locks`，只靠 `GIT_OPTIONAL_LOCKS=0` | `meta.git.noOptionalLocks=false`、`meta.degradations` 含 `GIT_BELOW_2_15` |
| 未开 `-CheckRemoteHead` | D19 不联网，默认分支漂移无法判定 | `DefaultBranchDrift="NotChecked"`、`meta.network.remoteCheckEnabled=false` |
| 目录数超 `-MaxScanDirs` | 发现阶段截断，报告不完整 | `meta.discovery.truncated=true` + **A 区醒目横幅** |
| 权限不足 / 只读目录 | 该目录或仓库被跳过，不提权 | `meta.skippedPaths[]`；仓库级 `status="skipped"` + `skipReason` |
| 包内 `runtime/` 不可写 | 日志/报告/隔离区/缓存整体降级到 `%LOCALAPPDATA%\GitHealth\runtime\` | `meta.locationDegraded=true`、`meta.runtimeDir` |
| 没有可用的 Python | 人面报告不生成；诊断/清理照常成功 | `meta.htmlReport.status=skipped`、`reason=no-interpreter` 或 `store-stub` |
| 模板被改坏 / 渲染超时 | 该次不出 HTML，机器面完整；`-RequireHtml` 时才是失败 | `meta.htmlReport.status=failed`、`reason=render-error\|template-missing\|render-timeout` |
| `-NoHtml` / `-Format Json` | 纯 JSON 模式（受支持形态） | `meta.htmlReport.status=skipped`、`reason=user-disabled` |
| `-NoLogFile` | 不产日志文件 | `meta.logDisabled=true`；HTML 日志面板显示「日志未落盘」 |
| 未装 git-lfs | `LfsFetch` 判定不适用 | `cleanup-plan.json` 中该组件无动作 |

细节见 [runtime-degradation.md](references/runtime-degradation.md)。

## 红线（每次都要遵守）

1. **产物不自我繁殖**：`runtime/`、`%LOCALAPPDATA%\GitHealth\`、`OutDir` 三者强制加入发现阶段
   的排除前缀（先建目录再取 `GetFullPath`，历史 bug 就是目录未建时 `Resolve-Path` 返回 null）。
2. **零污染**：`--no-optional-locks` + `GIT_OPTIONAL_LOCKS=0`，扫描前后 `index.lock` / `HEAD` / `index` mtime 全不变。
3. **零残留**：超时杀整棵进程树；扫描后不应有 `git.exe` / `ssh.exe` / `git-credential-manager.exe` 存活。
4. **密钥只留指纹**：任何报告（JSON / HTML / 日志 / plan）都不出现明文密钥，只有 `前4***后4`。
   URL 内联凭据的原文**只进隔离区备份**，不进任何报告。
5. **只读只出**：Python 渲染器**不写**任何非 HTML 文件、**不读**报告目录以外的路径、**不调** git
   （S-1）；PS 侧**不得**拼 HTML 字符串（S-2，源码扫描断言 0 处标签字面量）。
6. **屏幕不承载明细**：控制台只有计数型摘要与错误；明细唯一去处是 JSON / `*.log`，由 HTML 呈现。

## 参考文件

| 文件 | 何时读 |
|---|---|
| [references/exit-codes-and-output-contract.md](references/exit-codes-and-output-contract.md) | 需要解释退出码、stdout 契约、JSON 每个字段、三态语义 |
| [references/dimensions.md](references/dimensions.md) | 需要解释某个维度在查什么、用什么命令、怎么扣分、常见误报 |
| [references/runtime-degradation.md](references/runtime-degradation.md) | 跑在 5.1 / 老 Git / 离线 / 权限受限机器上，或结果"少了几个维度" |
| [references/security-and-readonly.md](references/security-and-readonly.md) | 解释为什么只读、为什么有跳过仓库、密钥如何脱敏 |
| [references/cleanup-architecture.md](references/cleanup-architecture.md) | 需要理解清理子系统的 Saga 事务、组件契约、journal 状态机 |
| [references/report-schema.json](references/report-schema.json) | 需要做解析校验 / 漂移检测时 |
| `cleanups/docs/<TaskId>.md` | 某个具体清理组件治什么病、怎么判定、如何补偿 |
| `render/templates/*.tpl` + `theme-*.css` | 要改报告视觉 / 加区块；改完跑 `render_report.py --check` |
| `render/viewmodel.py` | 要改派生显示属性（徽标、条宽、热力档、折叠默认值） |
| `tools/contrast-spec.json` | 要改配色；改完必须重跑 `check_contrast.py` 并保持全绿 |
| `tools/check_reading.py` | 要改页面结构；它把"结论先行/图形优先/折叠分层"12 条做成机械验收 |
| [references/human-surface-spec.md](references/human-surface-spec.md) | 要判断"这个区块该怎么呈现"；规范全文（三主轴 + 13 条禁止项 + ACC 验收表） |
| `KNOWN-DEVIATIONS.md` | 想知道哪些任务书要求没做到、为什么、影响面多大 |

## 常见坑

- **只看退出码**：0 不代表健康（见上）。
- **把 stdout 整体当 JSON**：stdout 前面全是人看的日志，只有**最后一行**是 JSON。
- **把 `null` 当"无问题"**：未运行维度的字段就是 `null`，看 `dimensionsRunIds` 确认。
- **忘记 `-NoL2OnHighRisk`**：默认开启按需 L2，全盘扫描遇到高风险仓库会明显变慢。
- **以为清理会删 stash**：`StashToBundle` 只给 stash 加 ref + 导出 patch，**不删**。
- **在 5.1 里跑出"深路径漏扫"**：用入口 shim 让它重入 pwsh，或显式接受降级。
- **对报告目录重新扫描**：默认已排除；手工改 `-OutDir` 到被扫描盘内也仍会排除，但最好别这么放。
- **把 HTML 缺失当成失败**：`meta.htmlReport.status` 才是唯一判据；退出码 0 + `skipped` 是正常形态。
- **在 PS 里改 HTML**：不要。改 `render/templates/`，PS 侧只负责把路径交给渲染器。
- **以为 `-Quiet` 会隐藏错误**：不会。它只压启动横幅，错误行与末行 JSON 摘要照常输出。
- **想从 HTML 里抠数据**：不要。人面为了可读做了聚合与裁剪，完整数据在 JSON 与日志里。
- **把「需你处理」当「需人工处理」**：前者含"清理失败/检查不全"等所有待办，后者只是状态机的一态。
- **忽略 `meta.htmlReport.reason`**：`no-interpreter` 是「这台机器没装 Python」，
  `render-error` 才是「模板/渲染器坏了」，两者处置完全不同。
