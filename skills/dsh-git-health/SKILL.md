---
name: dsh-git-health
description: 只读诊断 Windows 本机全部 Git 仓库的健康度（活跃度、脏工作区、悬置/已合并分支、同步、完整性、大文件、密钥泄露、Hooks、配置冲突、远程凭据、index.lock 等 D1–D24），产出机器可读 JSON（Agent 用）与人类可读 HTML。Use when the user asks for 仓库体检 / Git 健康检查 / 全盘扫描 Git / 僵尸仓库 / 悬置分支 / 待清理仓库 / git health / repo health / repo audit / 找出有风险的 Git 仓库。
license: MIT
metadata:
  version: "1.2.1"
---

# DSH Git Health

对 Windows 本机做一次**只读**的 Git 仓库全局体检：全盘发现 → L1/L2 分级诊断 →
产出 `report.json`（Agent 主产物）+ `summary.html`（人看）。

一句话边界：**只做只读诊断，不清理、不重写历史、不删除分支、不改配置。**
要清理请用别的工具（`git branch -d`、`git gc`、`git filter-repo` 等，本 skill 不代劳）。

## 何时调用 / 何时不调用

**调用**：用户想摸清机器上有多少 Git 仓库、哪些长期没动、哪些分支悬空、哪些仓库脏、
哪些藏了密钥、哪些 `.git` 可能坏了；或需要在动手清理前先拿到一份可核对的清单。

**不调用**：
- 只想看**单个**仓库的 `git status` / 日志 —— 直接跑 git 命令更省事。
- 需要**修复**：本 skill 只出报告，不动任何仓库。
- 非 Windows 环境：脚本按 Windows（PowerShell + Git for Windows）设计与验收。

## 先决条件

- Windows + PowerShell（推荐 `pwsh` 7；5.1 可用但降级，见 [runtime-degradation.md](references/runtime-degradation.md)）
- 本机 `git` 在 PATH 中（脚本会读取 `git --version` 判断能力）
- 无需管理员权限；无权限目录会被记入跳过清单，**绝不提权**

## 调用范式（默认参数即最安全值）

脚本位于本 skill 的 `scripts/` 下。设 `$S` 为 skill 目录，例如：

```powershell
$S = "$env:USERPROFILE\.dsh\skills\dsh-git-health"
```

**1）全盘 L1 快速扫描（默认参数，推荐起点）**

```powershell
pwsh -NoProfile -File "$S\scripts\git-health.ps1" -Format Json
```

默认值：`-Format Json`、`-ScanPath` 为空时枚举本地物理磁盘、L1（轻量）、
`-L2OnHighRisk` 开启（仅对高风险仓库补跑 L2）、不联网
（`-CheckRemoteHead` 关闭）、报告落 `%TEMP%\GitHealthReport\<时间戳>\`、
并发 `min(4, CPU 核数)`、增量缓存开启。

**2）指定路径 + 强制 L2 深度检查（慢）**

```powershell
pwsh -NoProfile -File "$S\scripts\git-health.ps1" -ScanPath D:\Work -L2 -Format Both -OutDir D:\Reports
```

**3）只要快：关掉按需 L2、限定并发、关缓存**

```powershell
pwsh -NoProfile -File "$S\scripts\git-health.ps1" -ScanPath D:\Work -NoL2OnHighRisk -MaxConcurrency 2 -NoCache -NoProgress
```

`git-health.ps1` 是入口 shim：5.1 下若检测到 `pwsh` 会自动重入 PS7，参数与退出码原样透传；
加 `-NoReenter` 可禁用重入。所有参数与内核一致（见 `scripts/Git-Repo-Health-Diagnostic.ps1`
的 `-?` 帮助）。

## 退出码语义（易错点先说）

| 退出码 | 含义 | Agent 处置 |
|---|---|---|
| `0` | 扫描**跑完**了 | 只代表没崩。**发现高危不会改变退出码**，必须读 JSON |
| `1` | 参数/前置失败（扫描根不存在、参数非法、Git 缺失） | 修正参数重试；不会产出有效报告 |
| `2` | 熔断或全线失败（连续 N 仓库全维度失败 / 所有仓库全维度失败） | 结果不可信，检查 Git 环境；看 `summary.failedCount` |

两条硬约定：

- **高危 ≠ 非 0**：判断风险只读 `summary.riskCounts` 与 `repositories[].riskLevel`。
- **部分失败仍为 0**：单仓库出错时退出码仍是 0，此时 `repositories[].status = "partial"`
  且 `summary.failedCount > 0`，结论只能“部分可用”。

完整契约（stdout 末行 JSON、字段字典、三态语义）见
[exit-codes-and-output-contract.md](references/exit-codes-and-output-contract.md)。

## 如何消费 JSON（Agent 必读）

报告默认路径：`%TEMP%\GitHealthReport\<yyyyMMdd-HHmmss>\report.json`
（若传了 `-OutDir` 则在 `<OutDir>\<时间戳>\report.json`）。

最稳的取路径方式：**解析 stdout 最后一行**（固定为一行压缩 JSON 摘要）：

```text
{"format":"Json","jsonPath":"...\\report.json","htmlPath":null,"exitCode":0,"exitCodeReason":"ok","summary":{...}}
```

然后按字段路径取值：

- 全局风险面：`summary.riskCounts.High / Medium / Low`，`summary.total`，`summary.skipped`
- 结果是否可信：`summary.failedCount`（>0 表示部分仓库诊断失败）、`meta.degradations`
- 高危清单：`repositories[] | where riskLevel == "High" | sort riskScore desc`
- 每个仓库的结构化问题：`repositories[].issues[]`（`code / severity / dimension / message`）
- 逐维度明细：`repositories[].dimensions["D7"].fields` + `dimensions["D7"].issues`
- 完整平铺字段：`repositories[].fields`（91 个原始字段，原生类型）

字段字典与三态语义见 [exit-codes-and-output-contract.md](references/exit-codes-and-output-contract.md)；
维度含义与扣分逻辑见 [dimensions.md](references/dimensions.md)。

## 降级矩阵（先看这里，避免误读结果）

| 环境 | 影响 | 报告中的体现 |
|---|---|---|
| PS 5.1 | 不支持 >260 深路径；启动更慢；JSON 编码仍为 UTF-8 无 BOM | `meta.runtime.isPwsh=false`、`meta.degradations` 含 `PS51_NO_LONGPATH` / `PS51_HOST` |
| Git < 2.15 | 不能注入 `--no-optional-locks`，只靠 `GIT_OPTIONAL_LOCKS=0` | `meta.git.noOptionalLocks=false`、`meta.degradations` 含 `GIT_BELOW_2_15` |
| 未开 `-CheckRemoteHead` | D19 不联网，默认分支漂移无法判定 | `DefaultBranchDrift="NotChecked"`、`meta.network.remoteCheckEnabled=false` |
| 目录数超 `-MaxScanDirs` | 发现阶段被截断，报告不完整 | `meta.discovery.truncated=true`、`meta.degradations` 含 `DISCOVERY_TRUNCATED` |
| 权限不足 / 只读目录 | 该目录或仓库被跳过，不提权 | `meta.skippedPaths[]`；仓库级 `status="skipped"` + `skipReason` |

细节与逐项影响范围见 [runtime-degradation.md](references/runtime-degradation.md)。

## 红线（每次都要遵守）

1. **报告不落被扫描盘**：默认 `%TEMP%`；`-OutDir` 指到被扫描盘内也会被自动排除，
   文件夹具里断言“报告目录不在任何仓库工作区/gitdir 内”。
2. **零污染**：只读探针 + `--no-optional-locks` + `GIT_OPTIONAL_LOCKS=0`，扫描前后
   `index.lock` / `HEAD` / `index` mtime / `.git` mtime / `git status` 全不变。
3. **零残留**：超时杀整棵进程树；扫描后不应有 `git.exe` / `ssh.exe` /
   `git-credential-manager.exe` 存活。
4. **密钥只留指纹**：任何报告（JSON/HTML）都不出现明文密钥，只有 `前4***后4`。
   详见 [security-and-readonly.md](references/security-and-readonly.md)。

## 参考文件

| 文件 | 何时读 |
|---|---|
| [references/exit-codes-and-output-contract.md](references/exit-codes-and-output-contract.md) | 需要解释退出码、stdout 契约、JSON 每个字段、三态语义 |
| [references/dimensions.md](references/dimensions.md) | 需要解释某个维度在查什么、用什么命令、怎么扣分、常见误报 |
| [references/runtime-degradation.md](references/runtime-degradation.md) | 跑在 5.1 / 老 Git / 离线 / 权限受限机器上，或结果“少了几个维度” |
| [references/security-and-readonly.md](references/security-and-readonly.md) | 解释为什么只读、为什么有跳过仓库、密钥如何脱敏 |
| [references/report-schema.json](references/report-schema.json) | 需要做解析校验 / 漂移检测时 |

## 常见坑

- **只看退出码**：0 不代表健康（见上）。
- **把 stdout 整体当 JSON**：stdout 前面全是人看的日志，只有**最后一行**是 JSON。
- **忘记 `-NoL2OnHighRisk`**：默认开启按需 L2，全盘扫描遇到高风险仓库会明显变慢。
- **在 5.1 里跑出“深路径漏扫”**：用 `git-health.ps1` 入口让它重入 pwsh，或显式接受降级。
- **对报告目录重新扫描**：默认已排除；若手工改 `-OutDir` 到被扫描盘内，仍会再次排除，
  但最好别这么放。
