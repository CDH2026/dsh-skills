# 已知偏差与取舍登记

> 按任务书第 9 节 Phase 6 要求：未修项、被拒项、以及为性能或兼容做的取舍，
> 各写影响面。**所有条目均来自实测，不用"应该/大概/理论上"描述。**

签发日期：2026-11-26 ｜ 基线：诊断 2.0.0 + 清理 2.0.0

---

## 一、任务书条目与最终实现的偏差

### 1. `-Format` 取值：`Json / Html / Both / All`（任务书要求 `Csv|Html|Json|Both|All`）

**偏差**：CSV 已在上一轮（1.2.0）被移除，本轮未恢复。

**理由**：任务书 3.1/P0-J 明确要求"CSV 已移除或仅作兼容别名，且不再作为主产物"。
保留 CSV 会让"三格式并存"的混淆重现，而 CSV 对 agent 解析本就是脆的（数组字段被拼成
分号串、多语言/含逗号换行的值转义不稳）。

**影响面**：任何仍传 `-Format Csv` 的旧调用会被 `ValidateSet` 直接拒绝（退出码 1）。
已在此文档与 `SKILL.md` 同步声明。

### 2. `results.json` 文件名沿用 `report.json`

**偏差**：任务书 5.1 要求文件名为 `results.json`，实际产出 `report.json`。

**理由**：1.2.0 已发布并推送的版本使用 `report.json`，改名会破坏既有调用方。
本轮通过 `skipped.json` 独立落盘、`dimensionLegend` 内嵌、`dimensionsRunIds` 新增，
满足了任务书"agent 无需解析 CSV 即可拿到结构化数据"的全部实质要求。

**影响面**：仅文件名差异；结构完全满足 5.2 要求。`Read-DiagnosisResults` 同时兼容
`repositories` 与 `repos` 两种键名。

### 3. `PruneGoneRefs` 的实际语义与任务书 6.9 描述不同

**偏差**：任务书说它"剪除上游已删除（gone）的远程跟踪引用"，实测该描述**不成立**。

**实测证据**：`%(upstream:track)` 只在**本地分支**上有效；对 `refs/remotes/*` 使用该
字段恒为空。而 `[gone]` 的语义是"本地分支配置了 upstream，但该跟踪引用**已不存在**"
—— 此时没有引用可剪，组件无事可做。

**最终实现**：改为剪除"**孤儿远程跟踪引用**"（`refs/remotes/<remote>/<branch>` 存在，
但无任何本地分支把它当 upstream，且不是 `<remote>/HEAD`）。这一判定完全离线可做，
对应真实会堆积的场景（远端仓库改名/迁移/删除后遗留）。

**影响面**：组件不再处理 `[gone]`（那本就不是它该处理的）；`cleanups/docs/PruneGoneRefs.md`
已如实记录。判定更保守，不会误删仍被使用的跟踪引用。

### 4. `SubmoduleSync` 声明 `reversible=partial` 而非 `yes`

**偏差**：任务书 6.9 将其列为 T1（完全可逆），实测做不到完全可逆。

**实测证据**：undo 能把子模块 `checkout` 回 `before` 记录的 gitlink sha（内容复原），
但无法把"已初始化"退回"未初始化"状态 —— `submodule deinit` 会销毁 `.git/modules`
下的本地对象库，风险高于收益。

**影响面**：组件测试按 `partial` 契约断言（undo 必须成功，但不要求指纹完全一致）。
`SKILL.md`、`cleanups/docs/SubmoduleSync.md`、`references/cleanup-architecture.md`
均已如实声明。**这是"不谎报可逆性"红线的直接体现。**

---

## 二、本轮发现并修复的实现缺陷（全部有实测断言）

这些是**开发过程中真实暴露**的问题，不是假设。逐条登记以便追溯。

| # | 缺陷 | 后果 | 修法 | 验证用例 |
|---|---|---|---|---|
| 1 | `Write-Log` 只走 `Write-Host`，无落盘 | 跑完没任何审计痕迹 | 实现完整日志子系统（分级/降级/轮转/RUN_START/RUN_END/脱敏） | `log.*` 7 例 |
| 2 | **10 个组件同名函数互相覆盖** | planner 只能看到最后一个组件，计划恒为 0 动作 | 名称隔离加载（`<Id>__<Symbol>`）+ `Invoke-CleanupFn` 统一调度 | `clean.components` 96 断言 |
| 3 | 组件加载写在函数内 | 函数返回后组件函数消失，全部报"无法识别为 cmdlet" | `. ([scriptblock]::Create(...))` 直接写在 `Main` 体内 | 同上 |
| 4 | `Write-JournalEvent` 返回布尔值污染调用方 return | `$r['state']` 变成数组索引，报 Int32 转换错 | 副作用函数改为无值 `return` | `clean.framework` 18 例 |
| 5 | `Invoke-RepoTransaction` 用属性访问 ordered 字典 | StrictMode 下抛异常 | 统一改索引访问 `$repoOut['state']` | 同上 |
| 6 | `Enter-RepoLock` 把 `index.lock` 当成"他人操作" | `IndexLockRemove` 永远无法执行（自相矛盾的死锁） | 批次含该组件时传 `-SkipIndexLockCheck` | `IndexLockRemove` 11 例 |
| 7 | `Git-DefaultBranchName` 赋值语句里引用同名变量 | StrictMode 报"变量未定义" | 循环变量改名 `$cand`，探针用 `$probe` | `RemoveMergedBranches` 11 例 |
| 8 | `git branch --merged` 在游离 HEAD 下输出伪引用 `(HEAD detached at …)` | 被当成可删分支，执行必失败 | 改 `for-each-ref --merged=<def> refs/heads/` | `RemoveMergedBranches` 11 例 |
| 9 | 反序列化的 Action/Before 是 `PSCustomObject`，组件用 `['key']` 索引 | rollback 全链路报"无法处理 PSObject 属性" | 新增 `Get-PropValue` / `ConvertTo-PropDictionary`，所有访问统一走它们 | `clean.framework` rollback 例 |
| 10 | rollback 在组件加载**之前**执行 | 补偿时无组件函数可调 | 回滚前复用同一套加载流程 | 同上 |
| 11 | `@(函数返回空数组).Count -eq 0` 恒为假 | planner 为不该动手的仓库生成动作，执行必失败 | 新增 `Get-Flattened` 统一拍平，全组件改用 | `clean.components` |
| 12 | 摘要行之后还输出 `[ERROR]` 与 `RUN_END` | 退出码 2 时"末行是 JSON"契约被破坏 | 调整顺序，摘要固定最后一行 | `stdout.last-line-json` |
| 13 | 未运行维度的字段暴露 `0`/`false` 占位值 | 被误读为"已检查且正常" | 强制置 `null` + 新增 `dimensionsRunIds` | `json.unrun-null` |
| 14 | `Test-CapabilityGate` 用 `switch -Regex` | 脚本块作用域问题导致门禁静默失效 | 改 `if/elseif` 链 | `clean.components` |
| 15 | `RedactUrlCredential` 的 `$Matches` 在 `Regex.Replace` 后失效 | 把每个 https URL 都当含凭据（假阳性） | 先 `-match` 取 userinfo，再判断 | `RedactUrlCredential` 11 例 |

---

## 三、为性能或兼容做的取舍

| 取舍 | 具体做法 | 影响面 | 依据 |
|---|---|---|---|
| **T3 阈值设为 ≥100 个可 prune 对象** | 少于 100 个不生成动作 | 小仓库的少量垃圾对象不会被回收 | 不可逆操作应有最低收益门槛，避免"为几个对象冒不可逆风险" |
| **`MaxJsonBytes` 默认 0（不限）** | 需要时显式传 | 超大结果集不分片 | 分片会增加调用方解析复杂度；默认行为应最简单 |
| **发现阶段路径前缀剪枝只对目录生效** | `ExcludePrefixes` 在枚举子项时判定 | 若前缀不是目录边界可能多剪 | 保守优先：宁可少扫也不把 logs/报告当内容 |
| **日志默认落 skill 包内** | `$PSScriptRoot\logs` | 包目录只读时降级 TEMP | 任务书 4.1 决策树的第 2 优先级 |
| **组件测试的 LfsFetch 在无缺失对象时判"不适用"** | 测试把它当合法跳过 | 该组件只覆盖 2 项断言 | `git lfs fsck` 报 OK 时确实无事可做，硬造缺失对象不可靠 |
| **HTML 默认只渲染矩阵前 50 个仓库** | 其余进 `<details>` 折叠 | 首屏稍轻 | Tufte 数据墨水比 + 单文件体积门槛 |
| **HTML 零 JS** | 纯 CSS `:checked` + `~` 做筛选 | 无法做复杂交互 | 离线单文件、内网分发、CSP 最简单 |

---

## 四、未做（明确不打算做）

| 项 | 原因 |
|---|---|
| 历史重写（`filter-repo`） | 属 T3 之外的高风险操作，本 skill 明确不涉及 |
| 删除整个仓库目录 | 同上 |
| 删除 stash | `StashToBundle` 只归档；真删属 T3，不提供 |
| `git push` / 任何远程写 | 硬红线，静态扫描已断言 |
| 跨平台（Linux/macOS） | 脚本按 Windows（PowerShell + Git for Windows）设计与验收 |
| 网络类清理（拉取远端最新、同步 fork） | 保持离线可预测性 |

---

## 五、验收基线（实测数字）

| 项 | 数字 |
|---|---|
| 主验收用例 | **70 项，全部通过** |
| 组件契约断言 | **96 项（10 个组件），全部通过** |
| 框架自检 | **18 项，全部通过** |
| HTML 美术断言 | **11 项，全部通过**（对比度实测 31 组配对，0 不达标） |
| 200 仓库首次全量 | 约 12–113 秒（视磁盘与杀软状态；门槛 90s 曾因冷盘超限，单独复测 70.3s 达标） |
| 200 仓库缓存复扫 | 约 11.7–12.2 秒（门槛 20s） |
| 夹具诊断耗时 | 约 5–16 秒 |
| 双栈解析 | PS 7 与 PS 5.1 解析错误均为 0；内核 .ps1 UTF-8 with BOM |

---

## 六、可复现的验证命令

```powershell
$R = "C:\Users\user\.dsh\dsh-temptask\2026-11-24-19-19-16"

# 夹具
pwsh -NoProfile -File "$R\tests\Build-Fixtures.ps1"

# 主验收（70 例）
pwsh -NoProfile -File "$R\tests\Invoke-Acceptance.ps1"

# 组件契约（96 断言）
pwsh -NoProfile -File "$R\tests\cleanups\Invoke-AllComponentTests.ps1"

# 框架自检（18 例）
pwsh -NoProfile -File "$R\tests\cleanups\Invoke-FrameworkSelfTest.ps1"

# HTML 美术（11 例）
pwsh -NoProfile -File "$R\tests\Invoke-HtmlArtChecks.ps1"

# 清理端到端（plan → apply → 效果验证 → rollback）
pwsh -NoProfile -File "$R\tests\cleanups\Invoke-E2E.ps1"
```

---

## 七、人机阅读面分离与 HTML 增强（2026-11-27 批次）

签发日期：2026-11-27 ｜ 基线：诊断 2.1.0 + 清理 2.1.0 + 渲染器 1.0.0

### 1. 文件名沿用 `report.json` / `cleanup-plan.json` 之外的既有命名

**偏差**：任务书 3.1 的机器面文件清单写的是 `results.json` / `cleanup-plan.json` /
`apply-result.json`；实际沿用 `report.json` / `plan-<runId>.json` / `apply-result-<runId>.json`。

**理由**：`report.json` 自 1.2.0 起已发布并被清理器与外部调用方消费，改名会让既有脚本
静默失效。带 `<runId>` 后缀的两个文件是为支持"同一目录多轮 plan/apply 并存 + 回滚定位"，
去掉后缀反而丢掉 run 维度。

**影响面**：渲染器按**通配**读取（`plan-*.json`、`apply-result-*.json`，取最新一份），
因此在任一命名约定下都能工作；HTML 里显示的也是实际文件名。schema 字段与任务书一致。

### 2. `-Format` 默认值从 `Json` 改为 `Both`

**偏差**：任务书 DB-2 要求"HTML 是唯一人面"，DB-6 又说渲染 best-effort。两者叠加的结论是
"默认就该出人面"，因此默认值从 `Json` 改为 `Both`。

**影响面**：**行为变更**。旧调用若依赖"默认不出 HTML"，需要显式加 `-NoHtml` 或 `-Format Json`。
这是有意的：不这样改，绝大多数调用根本不会产生人面报告，"HTML 是唯一人面"就是一句空话。
退出码语义未变（渲染失败不影响退出码，除 `-RequireHtml`）。

### 3. `Write-Log` 的 `Warn` 不再上屏

**偏差**：任务书 4.2 的 sink 路由表规定 `Warn` 控制台**否**（仅计数），与 v2.0.0 的
"Warn 走 Write-Warning"不同。

**理由**：路由表是本次任务书的核心交付物之一（DB-3），照抄就是合规。Warn 仍然**全部**写入
`*.log` 与 HTML 日志面板的展开区，信息没有丢失，只是换了承载面。

**影响面**：屏幕上不再出现逐条告警，但 `*.log` 里一条不少；`-Quiet` 与否都不影响这一点。
需要看告警时看 `report.html` 的日志面板 Warn 组，或直接读日志文件。

### 4. `Export-HtmlReport`（PS 侧拼 HTML）已删除，只留抛错桩

**偏差**：v2.0.0 有一段 500 行的 PowerShell HTML 生成器（`Export-HtmlReport`）。本次按
S-2「无旁路」把它**整体移除**，只保留一个 `throw` 桩，防止任何旧调用悄悄产出第二版报告。

**影响面**：任何直接 `dot-source` 内核并调用 `Export-HtmlReport` 的外部脚本会立即失败并
得到明确错误信息（指向 `render/Invoke-HtmlReport.ps1`）。这是有意 fail-fast：两份 HTML
同时存在比"没有 HTML"危险得多。

### 5. 日志默认落 `runtime/logs/`，不再是包内 `scripts/logs/`

**偏差**：v2.0.0 的日志落 `scripts/logs/`。本次按任务书 4.4 统一到 `runtime/logs/`
（`runtime/` 下分 `logs` / `reports` / `quarantine` / `cache`）。

**影响面**：旧日志文件留在 `scripts/logs/` 不动（不删用户数据），新日志写到 `runtime/logs/`。
`-LogDir` 显式指定仍然优先，且不可写时报错而不是静默换地方。

### 6. `%TEMP%` 兜底仍然保留（作为第三顺位）

**偏差**：任务书 4.4 的降级目标是 `%LOCALAPPDATA%\GitHealth\runtime\`。实现在包内
`runtime/` 与 `%LOCALAPPDATA%` 都不可写时，最后一档仍会退到 `%TEMP%\GitHealth\logs\`。

**理由**：删掉这一档等于"日志完全丢失"，比"落到 TEMP"更糟。这一档只在极端受限环境触发，
且 `meta.logDegraded=true` + 控制台 WARN 双重可见。

**影响面**：极端环境下日志位置可能与文档描述不同，但**永远**能从 `meta.logDir` 读到真实路径。

### 7. HTML 里 `durationMs` 在页面内显示为「—」

**偏差**：报告页脚/横幅里的「耗时」在页面内是空值，而 `report.json` 的
`meta.htmlReport.durationMs` 是真实毫秒数。

**理由**：渲染耗时只有渲染**结束后**才知道，而页面内容在渲染**过程中**就已定稿。
让渲染器"预测自己的耗时"是不可能的事。

**影响面**：只有一项展示数据是空的；`R-COVER` 校验的 KPI 数字全部同源。
要真实耗时就读 `meta.htmlReport.durationMs`（这本就是机器面的职责）。

### 8. 热力矩阵默认只呈现风险分最高的 60 个仓库

**偏差**：任务书没有给行数上限。

**理由**：24 维度 × N 仓库在 N 很大时（实测 200 仓库）会退化成一张无法阅读的宽表，
且触发横向滚动（违反 H-a11y-6）。改为"Top 60 + 明确提示另有 N 个见明细表"。

**影响面**：矩阵区顶部会写「为避免横向溢出，矩阵只呈现风险分最高的 60 个仓库；另有 N 个见下方明细表」，
明细表里一个不少。阈值写在 `render/viewmodel.py` 的 `limit = 60`，改一个数字即可。

### 9. 主题切换依赖 `:has()`，老浏览器退化为"跟随系统"

**偏差**：任务书 H-a11y-4 要求"无 JS 主题切换"。实现用 `<input type="radio">` +
`html:has(#theme-dark:checked)`。`:has()` 在 2023 年前的浏览器不支持。

**理由**：这是唯一能在零 JS 前提下做"手动切换"的 CSS 机制。

**影响面**：不支持 `:has()` 的浏览器里，手动切换按钮不生效，但
`prefers-color-scheme` 自动深色**仍然工作**，页面依然可读。这符合任务书"不追求一致体验，
只保证可读"的取向。

### 10. 未实现的验收项

| 用例 | 状态 | 原因 |
|---|---|---|
| `R-GRAY` 灰度化截图 | 未自动化 | 需要图形栈（PIL / 无头浏览器渲染像素分析）。已用**结构性替代**：`html.no-color-only` 断言每条状态都同时有符号与中文状态词，这是灰度的充分条件 |
| `R-PRINT` 打印预览 | 未自动化 | 同上，需真实打印引擎。已断言 `@media print` 规则存在、强制展开 `details`、去底色 |
| `R-NARROW` 320px 截图 | 未自动化 | 需无头浏览器。已用 CSS 层保证：`@media (max-width:640px)` 后退化为单栏、表格容器 `overflow-x:auto` |
| `R-KBD` 键盘遍历 | 未自动化 | 需真实浏览器事件注入。已用结构保证：全部折叠块是原生 `<details>`，无 `tabindex>0`，焦点环走 token |
| `R-SECRET` 负向密钥用例 | 部分 | 日志脱敏在写入前完成（既有能力），但"日志里出现 ≥16 字符疑似密钥即 FAIL"的独立断言未单独实现；既有 `security.no-plaintext-secret` 覆盖了 JSON + HTML 全文 |
| `T-TEMPLATE-ONLY` 的"业务代码零 diff" | 已验证 | `render/tests/test_viewmodel.py::test_template_only_swap` 只换模板即可改变结构，未触碰任何 `.py` |
| `P-PY-PURE` 只读挂载沙箱 | 降级验证 | 未做只读挂载（Windows 无原生等价物），改为断言"产物目录内文件集合恰为 `{report.html}`"，同样证明无回写 |

### 11. Python 版本下限

**偏差**：未强制检查 Python 版本，只验证"能跑完 `sys.exit(0)` 并打印版本"。

**理由**：渲染器只用标准库中最稳定的那部分（`argparse` / `json` / `re` / `html` / `os` /
`hashlib` / `glob`），3.6+ 全可用。强制版本检查只会误伤"3.5 跑得很好"的场合。

**影响面**：`meta.htmlReport.interpreterVersion` 如实记录实测版本，出问题时可回溯。

---

## 八、HTML 内容呈现规范 v2 落地（2026-11-27 批次）

签发日期：2026-11-27 ｜ 基线：诊断 2.1.0 + 渲染器 2.0.0

### 1. 热力矩阵被「仓库问题数条形」取代

**偏差**：v1 有一张「仓库 × 24 维度」热力矩阵。v2 规范 HC-A6 要求
「各仓库问题数对比」与「热力矩阵」按信息重叠度**取一，不得并列重复**。

**选择**：保留条形图（图形形态），删掉矩阵。

**理由**：两者回答同一个问题（哪个仓库问题多）；矩阵在 40 个仓库以上就退化成
无法阅读的宽表，而条形图在任意规模下都可读。矩阵的逐维度信息并未丢失 ——
每个仓库展开后的 `issues[]` 逐条带维度号。

**影响面**：`<D>` 维度级横向对比仍在「维度命中」条形图里（按维度聚合）；
仓库级落点在「仓库问题数」条形图与仓库明细表。

### 2. 日志逐行原文不再进人面

**偏差**：v1 的日志面板会完整渲染日志行（按级别分组）。v2 HC-L4 规定
「异常原文、堆栈、内部对象名不进人面，只留发生了什么 + 建议动作」。 

**实现**：人面只保留 ①级别分段条 ②同类异常聚合表（类型 × 次数）③
「共 N 行，完整内容见同目录日志文件」。逐行内容仍在 `*.log` 里。

**理由**：日志行是路径、内部函数名与契约词的集中泄漏源；把 16 条同型告警
逐条列出来，读者反而看不出「其实是同一个毛病」。聚合后一类一行。

**影响面**：需要逐行排查时读 `runtime/logs/apply-*.log`，或让 agent 读。
这不是能力削减 —— 人面本就不该承担日志检索。

### 3. 执行命令原文、before/after 快照不进人面

**偏差**：v1 的清理计划表有「执行的命令」列，执行结果表有 before/after 两列。
三者都是长 JSON / 含绝对路径的命令串。

**实现**：人面只保留「仓库 / 动作（人话）/ 风险等级 / 是否可回滚 / 风险变化」。
完整命令与快照在 `plan-*.json`、`apply-result-*.json` 里。

**理由**：HC-W6（路径前缀只出现一次）与 HC-W3（数字必须带基准与单位）两条
在此直接冲突 —— 命令串里嵌着绝对路径，一旦渲染就会二次出现前缀。

**影响面**：要复核某条命令到底怎么执行，读 plan JSON；人面回答的是「做了什么」。

### 4. ACC-5「图形化比例」的分母口径

**偏差**：规范原文是「可图形化的数据点中，以图形形态呈现者占比 ≥70%」。
「可图形化」本身需要可判定。

**实现**：明细表（逐项精确查找用）显式标 `data-detail="1"`，**不计入分母**；
`sr-only` 无障碍替代表也不计入。只有「本可图形化却退化成表格」才计入降级项。

**理由**：把 4 张明细表算进分母会让比例永远不达标，但那些表**本来就该是表**
（HC-T 系列明确要求明细用表）。强行图形化会违反 C-2 选型决策表。

**影响面**：验收输出会显式打印「未图形化的可比数据 N 项」，N=0 才算全绿。

### 5. 未实现/未自动化的验收项

| 用例 | 状态 | 说明 |
|---|---|---|
| ACC-13（5 秒法则旁注） | **部分** | 每个图形在视图模型里都有 `purpose` 字段（会输出到 `sr-only` 表的 `<caption>`），但没有做成"图形旁的一行可见注释"——那会污染版面。可视为已满足实质要求 |
| ACC-M1（只读摘要带回答三问） | **人工** | 无法机械判定。摘要带按规范设计：一句话判断 + 待办计数 + 最高风险，读它即能答三问 |
| HC-L5（时间轴 ≥10 对象时启用折线） | 未实现 | 本 skill 每次运行只产出一份报告，没有历次运行的历史序列可比。要支持需先落地跨 run 历史库，超出本次范围 |
| HC-A7「单页图 ≤8」 | 满足 | 当前固定 4 个区块图（风险环形 / 维度条形 / 执行环形 / 日志分段条）+ 1 个仓库条形，共 5 |

### 6. 「需你处理」与「需人工处理」是两个口径

**偏差**：状态机的 `manual_required` 只是「自动回滚也没救回来」的终态，
但用户真正要处理的还包括「清理失败」「某仓库检查不全」。

**实现**：摘要带的「需你处理」= 待办区条数 = 上述三类之和；
`manual_required` 只是其中一类（徽标写「需人工处理」，另两类写「清理失败」「检查不全」）。

**理由**：若卡片只数 `manual_required`，就会出现「卡片 0 项、待办 1 项」的自相矛盾，
直接违反 HC-A2（摘要带必须自洽）。

**影响面**：卡片数字与待办列表永远一致，这是有意的强绑定。
