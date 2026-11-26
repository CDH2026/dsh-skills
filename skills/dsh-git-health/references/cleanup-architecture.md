# 清理子系统架构

诊断链路是只读探针，清理链路是可写事务。两者**进程隔离、代码隔离、产物隔离**，
唯一接口是诊断产出的 `report.json`。

## 为什么这样分层

| 决策 | 依据（方法名 + 出处 + 核验日期 2026-11-26） |
|---|---|
| 一个编排器 + 每动作一个文件 | **微内核/插件架构**（Buschmann 等《POSA Vol.2》, Wiley 1996）；**单一职责**（R. C. Martin, *The Principles of OOD*, 1996）；**Unix Rule of Modularity**（E. S. Raymond, *The Art of Unix Programming*, 2003） |
| 集中式编排而非编舞 | 编排自带事务管理与错误处理；编舞在容错场景下调试困难（ByteByteGo, *Orchestration vs. Choreography*） |
| 注册表 + 按顺序执行 | 语义照抄 `git maintenance run --task=<t>`（Git 官方手册，2.30 引入）：可重复指定、按给定顺序执行 |
| 事务边界 = 单仓库 | **Saga**（Garcia-Molina & Salem, ACM 1987, Princeton TR-070-87）：Ti 配补偿 Ci，失败按 `Cj..C2,C1` 逆序；**外层不提供完全原子性** —— 这正是本场景想要的仓库间隔离 |
| Test/Set 幂等契约 | **PowerShell DSC 资源契约**（Microsoft Learn，Get/Test/Set） |
| plan/apply + drift refresh | **Terraform**（Hashicorp, *Detecting and Managing Drift*）：plan 只算不做，apply 前 refresh 对账 |
| 命令对象化 + undo | **GoF Command 模式**（*Design Patterns*, 1994）：请求对象化 → 可获得日志、事务、撤销 |
| 管理操作一次性进程 | **Twelve-Factor App** 第六/十一条 |

## 文件布局

```
Git-Clean-Orchestrator.ps1      编排器内核（注册/契约/事务/日志/隔离区）
git-clean.ps1                   入口 shim（重入 pwsh 7，参数与退出码透传）
cleanups/
  registry.json                 唯一注册事实源（id / file / order / tier / enabled）
  CleanUp.<TaskId>.ps1          每动作一个文件
  docs/<TaskId>.md              每动作一份文档
tests/cleanups/
  Test-<TaskId>.ps1             每动作一个测试入口
  Invoke-ComponentTest.ps1      通用契约断言 + 按 TaskId 的专属夹具
  Invoke-FrameworkSelfTest.ps1  事务层自检（18 例）
  Test-Contracts.ps1            10 组件契约校验
```

## 组件契约（6 个符号，缺一即注册失败）

| 符号 | 职责 | 幂等要求 |
|---|---|---|
| `Get-CleanupMeta` | 返回 `id, name, tier, dimensions[], appliesWhen, reversible, riskBefore, riskAfter, requiresCapabilities[], minGitVersion, summary, order` | 纯数据，无副作用 |
| `Test-CleanupApplicability` | 只读判断"这个仓库有没有这个病" | **只读** |
| `Get-CleanupSnapshot` | 采集 `before` 快照（ref sha / 文件哈希 / 路径存在性） | 只读 |
| `New-CleanupAction` | 生成计划动作对象，**不执行任何东西** | 只读，可序列化 |
| `Invoke-CleanupApply` | 执行，逐条写 journal | 执行前 re-check，已达标返回 `noop` |
| `Undo-CleanupApply` | 补偿：优先反向操作，不可用则从快照恢复 | **必须幂等** |

### 组件禁止做的事

- 自己 `exit`、自己 `Write-Host`（日志一律经注入的 `Write-Log`）
- 自己 spawn 未经 `Invoke-Git` 包装的 git 进程（会失去防污染、超时、进程树清理）
- 处理"要不要做"的策略（属 registry + 编排器参数，Unix Rule of Separation）

## 名称隔离加载（关键实现细节）

10 个组件每个都导出**同名**的 6 个契约函数。若在同一作用域依次 `dot-source`，
后加载的会覆盖先加载的，最终只有最后一个组件可用 —— planner 会把其余 9 个
全判为"不适用"，计划恒为 0 个动作。

**解法**：加载时把 6 个符号机械重写为 `<TaskId>__<Symbol>` 再 dot-source；
调度统一经 `Invoke-CleanupFn -Component <handle> -Name <契约名>` 转发。

```powershell
# 磁盘上仍严格要求 6 个契约符号（契约校验不变）
$rewritten = Get-ComponentRewrittenSource -ComponentPath $cpath -Id $comp.id
. ([scriptblock]::Create($rewritten))    # 必须在 Main 体内！
$check = Test-ComponentLoaded -Id $comp.id
```

**为什么不用 `New-Module` 隔离**：模块有独立 `SessionState`，组件里的
`$Script:OrchestratorConfig` / `Invoke-Git` / `Write-Log` 会解析不到
（它们定义在编排器作用域）。前缀重写既隔离名字，又保持共用基础设施可见。

**作用域陷阱**：`dot-source` 的作用域是**包含它的那个作用域**。一旦包进任何
函数，函数返回后组件函数即消失，后续调用全部报"无法识别为 cmdlet"。
所以 `. ([scriptblock]::Create(...))` 必须直接写在 `Main` 体内。

## 数据流

```
report.json ──planner（只读聚合，不重跑 git）──▶ plan-<runId>.json
                                                      │
                                              -Apply  │
                                                      ▼
                                        journal-<runId>.jsonl（WAL）
                                                      │
                                                      ▼
                                       apply-result-<runId>.json
                                          + rollback-<runId>.ps1
                                          + quarantine/<runId>/manifest.json
```

planner **只消费 `report.json` 的字段**决定是否适用（例如 `DanglingBranchCount>0`
→ 生成 `PruneGoneRefs` 动作）。禁止 planner 重新调用 git 判断病情 —— 那会造成
"报告说有问题、计划说没有"的漂移。

**唯一例外**：`Get-CleanupSnapshot` 允许执行只读采集，因为快照必须是计划时刻的真实状态。

## journal 状态机

```
pending → preparing → applied → committed
              │           │
              └── failed ──┴→ compensating → compensated
                                 │（补偿失败，指数退避 1s/4s/16s，≤3 次）
                                 └→ manual_required（不阻塞其他仓库/动作）
```

**崩溃恢复**：启动时扫 journal，凡 `preparing` 无 `applied`、或 `applied` 无
`committed` 的 `actionId` 判为上次残留：

| 现场校验结果 | 处置 |
|---|---|
| 仅 `preparing`，无 `applied` | 标 `aborted_before_effect`（**不盲目补偿** —— 补偿本身可能造成破坏） |
| `applied` 无 `committed` | 尝试补偿；无法恢复动作上下文则 `manual_required` |
| `compensating` 中断 | `manual_required`，保留现场 |

**补偿前必须校验 `before` 仍然有效**：当前 sha 与 `before` 不一致（外部改动）→
**不强行覆盖**，转 `manual_required` 并保留现场（Saga 不保证隔离性，
语义锁是替代方案）。

## 仓库级锁（语义锁）

进入仓库事务前，在该仓库 `.git/` 下用 `FileMode::CreateNew`（原子创建）建
`health-clean.lock`（含 PID + runId）。已存在则整仓 `skipped_locked`，
不报错、不重试删除；`finally` 必删。

**死锁规避**：`.git/index.lock` 的存在本身会被当成"他人正在操作"。
当本批次含 `IndexLockRemove` 时，它以 `-SkipIndexLockCheck` 放行 ——
否则该组件永远无法执行（自相矛盾的死锁）。

## 隔离区与 manifest

一切删除先入 `%TEMP%\GitHealth\quarantine\<runId>\`，并写 `manifest.json`：

```json
{ "originalPath": "...", "quarantinedAs": "...", "sha256": "...",
  "repo": "...", "actionId": "...", "taskId": "...",
  "quarantinedAt": "...", "retentionDays": 14, "expiresAt": "..." }
```

`QuarantineHooks` 是例外：它把 hook 移到仓库内 `.git/hooks-quarantine/`
（保住 hook 语义），因此不进全局隔离区的 manifest。

## 退出码

| 码 | 含义 |
|---|---|
| 0 | 全部动作 `committed` 或 `noop` |
| 1 | 计划文件非法 / 参数错 / 契约不完整 / 无任何可执行动作 |
| 2 | **部分完成**：存在 `failed`/`compensated`/`manual_required` |
| 3 | 致命：git 缺失、journal 无法写、隔离区无法创建、熔断触发 |

熔断（`-CircuitBreakerThreshold`，默认 5）只针对"连续 N 个仓库失败且 `error.code`
属环境类（`EACCES`/`ENOENT`/`ETIMEDOUT`/`GIT_FAIL`/`LOCKED`）"。

## 首批组件一览

| TaskId | Tier | 维度 | 可逆性 | 一句话 |
|---|---|---|---|---|
| `PruneGoneRefs` | T1 | D3 | yes | 剪除孤儿远程跟踪引用（无本地分支使用、非 remote HEAD） |
| `RemoveMergedBranches` | T1 | D3 | yes | 仅删已合并进默认分支的本地分支（用 `-d`，绝不 `-D`） |
| `ReattachDetachedHead` | T1 | D11 | yes | 游离 HEAD 切回默认分支（工作区必须干净） |
| `SubmoduleSync` | T1 | D10 | **partial** | 同步并初始化子模块（内容可复原，初始化状态不可回退） |
| `LfsFetch` | T1 | D10 | na | 拉取缺失 LFS 对象（纯增量下载） |
| `IndexLockRemove` | T2 | D24 | yes | 清除陈旧 index.lock（先验龄，再入隔离区） |
| `QuarantineHooks` | T2 | D16 | yes | 可疑 hooks 移入仓库内隔离目录（不删） |
| `StashToBundle` | T2 | D2 | yes | stash 归档为 ref + patch（**不删 stash**） |
| `RedactUrlCredential` | T2 | D7/D17 | yes | 移除 URL 内联凭据（原文只进隔离区） |
| `GcUnreachable` | T3 | D5/D15 | **no** | 回收不可达对象（必须先 bundle + verify，失败即拒） |

## 已知边界（如实登记）

1. **`PruneGoneRefs` 不处理 `[gone]` 状态的引用**。
   `%(upstream:track)` 报 `[gone]` 的前提是本地分支配置了 upstream 而该跟踪引用
   **已不存在** —— 此时没有引用可剪，本组件无事可做。它实际处理的是"孤儿远程跟踪
   引用"（远端改名/迁移后遗留、无本地分支使用），这一判定完全离线可做。
2. **`SubmoduleSync` 的 `reversible=partial`**。undo 能把子模块 checkout 回
   `before` 记录的 gitlink sha（内容复原），但无法把"已初始化"退回"未初始化"
   —— `deinit` 会销毁 `.git/modules` 下的本地对象库，风险高于收益。
3. **`GcUnreachable` 不做自动补偿**。T3 不可逆，undo 只返回 `manual_required`
   并给出从 bundle 重建的指引，不假装能原地回滚。
4. **`LfsFetch` 在没有缺失对象时判定"不适用"**。这是正确行为，不是缺陷：
   `git lfs fsck` 报 OK 时没有可做的事。
