# 维度说明（D1–D24）

每个维度：**查什么 → 用什么命令/数据源 → 扣多少分 → 哨兵与三态 → 常见误报**。

字段级定义见 [exit-codes-and-output-contract.md](exit-codes-and-output-contract.md) §4。

风险分最终映射：`≥70 High`、`≥40 Medium`、`<40 Low`（上限 100）。

| 阶段 | 维度 | 何时运行 |
|---|---|---|
| L1 | D1、D2、D3、D4、D5(对象统计)、D7、D8、D9、D10、D11、D12、D13、D14、D15、D16、D17、D18、D19、D20、D22、D23、D24 | 默认 |
| L1+L2 | D5(fsck) | L2 |
| L2 | D6、D21；D3 的“已合并未删除” | L2 |

L2 触发条件：显式 `-L2`，或（默认）`-L2OnHighRisk` 且 L1 初评 `riskLevel=High`。
`-NoL2OnHighRisk` 可关闭按需 L2。

---

## D1 活跃度（僵尸 / 陈旧）

- 查什么：最近一次提交距今多久。
- 数据源：`git log -n <HotspotCommits> --format=%ct --name-only`（与 D8 共用一次）。
- 扣分：`Zombie`（≥ `-ZombieDays`，默认 365）**+25**；`Stale`（≥ `-StaleDays`，默认 90）**+8**。
- 三态：`ActivityStatus = Empty` 表示空仓库（无提交）；`null` 表示未跑。
- 误报：长期归档仓库本就应停更；按需调整 `-ZombieDays/-StaleDays`。

## D2 工作区脏状态 / Stash

- 数据源：批量预取的 `git status --porcelain`；stash 优先读 `.git/logs/refs/stash`（零子进程），
  缺失时回退一次 `git stash list`。
- 扣分：`Dirty` 且 `StashCount ≥ 10` 时 **+8**（单脏不扣分，只作为 info issue）。
- 三态：`DirtyStatus = Unknown` 表示 `status` 执行失败。
- 误报：构建产物未 ignore 会显脏，但那是仓库自身问题。

## D3 悬置分支 / 已合并未删除

- 数据源：一次 `git for-each-ref --format='%(refname)|%(objecttype)|%(upstream:short)|%(upstream:track)' refs/heads refs/tags`
  （D3+D4+D20 合并为 1 个子进程）。
- 语义：
  - `upstream:short` 为空 → 无上游（`BranchesNoUpstream`）；
  - `upstream:track` 含 `gone` → 上游已消失（`DanglingBranches`）；
  - L2 的 `git branch --merged <base>` → `MergedButNotDeleted`（独立字段，不复用 dangling）。
- 扣分：gone 分支 1–4 个 **+n**，≥5 个 **+min(15, 10+(n−5))**；无上游 ≥3 个 **+10**。
- 误报：`gone` 常见于远程分支被删但本地仍保留，语义正确；无上游对“纯本地分支”是常态，
  因此门槛设为 ≥3。

## D4 本地 / 远程同步

- 数据源：同上 `for-each-ref` 的 `upstream:track`，按全分支汇总 ahead/behind。
- 扣分：`BranchesBehind ≥ 50` **+10**；`SyncStatus = Diverged` **+6**。
- 三态：`NoUpstream`（全部无上游）/ `Unknown`。
- 误报：离线机器上 ahead/behind 反映的是上次 fetch 的状态，不代表当前远端。

## D5 对象库完整性与体积

- 数据源：读 `.git/objects` 与 pack `.idx` 头部（v1/v2）统计松散/打包对象；
  L2 跑 `git fsck --connectivity-only --no-dangling`（独立 `-FsckTimeoutSec`，默认 120s）。
- 扣分：`FsckStatus` 为 `Issues` / `Failed` / `Timeout` 时 **+15**。
- 三态：L1 不设置 `FsckStatus`（`null`）；`Issues` 明细在 `FsckIssues`。
- 误报：巨大仓库 fsck 可能超时 → 记 `Timeout` 并加告警（不静默）。

## D6 历史大文件（L2）

- 数据源：`git rev-list --objects --all` 流式扫描（超 200 万行即停）。
- 扣分：`LargeBlobCount ≥ 5` 或 `MaxBlobBytes ≥ 100MB` **+12**。
- 误报：历史大文件不一定需要清理；是否清理是决策，不是诊断结论。

## D7 敏感信息泄露（工作区）

- 数据源：`git ls-files` 列表 + 扩展名预筛 + 文件级联合关键词正则 + 16 条规则 + 熵阈值；
  配额 `-SecretScanFiles`（默认 500）。
- 扣分：命中 1 条 **+min(30, 20+5×(n−1))**。
- 输出：`规则=前4***后4@路径`，**不含明文**。
- 误报：假密钥、示例 key；规则内置 allow 列表。

## D8 代码热点

- 数据源：与 D1 共用的一次 `git log --name-only`。
- 不扣分，输出 `HotspotTopFiles` / `HotspotScore` 供人工判断。

## D9 项目卫生

- 数据源：根目录文件名匹配（README / LICENSE / .gitignore），零子进程。
- 扣分：缺 LICENSE **+5**（`HygieneScore` 0–3 仅展示）。

## D10 LFS / 子模块

- 数据源：`.gitattributes` 解析 `filter=lfs`；有 `.gitmodules` 才跑
  `git submodule status --recursive`。
- 扣分：`LFSMissing` 非空 **+5**；`SubmoduleUninitialized` / `SubmoduleDrifted` > 0 **+8**。

## D11 游离 HEAD / 工作树

- 数据源：`.git/worktrees` 目录 + HEAD 形态；必要时 `git worktree list --porcelain`。
- 扣分：`Detached = true` **+8**。

## D12 浅克隆 / 部分克隆

- 数据源：`.git/shallow` 是否存在、`remote.*.promisor` / `partialclonefilter` 配置。
- 扣分：`IsShallow` **+6**；`IsPromisor` **+6**。
- 误报：浅克隆在 CI 中是刻意优化。

## D13 replace-refs / grafts / commit-graph

- 数据源：读 `refs/replace/` + `packed-refs` + `info/grafts`（等价 `git replace -l`，零子进程）。
- 扣分：`ReplaceRefCount > 0` 或 `HasGrafts` **+6**。

## D14 对象库 alternates

- 数据源：`objects/info/alternates`。
- 扣分：`HasAlternates` **+4**。语义：仓库依赖外部对象库，迁移会坏。

## D15 reflog / gc 状态

- 数据源：读 `.git/logs/HEAD`；`gc.auto` / `gc.autodelta` 复用一次性配置解析。
- 扣分：`ReflogCount ≥ 1000` **+5**。

## D16 Hooks 异常

- 数据源：`core.hooksPath`、`.git/hooks` 下非 `*.sample` 文件。
- 扣分：`HookCount ≥ 3` **+5**。
- 误报：正常的 GitFlow 也常用 hooks。

## D17 配置分层冲突

- 数据源：`git config --list --show-origin`（全局只解析一次，仓库层读 `.git/config`）。
- 扣分：`ConfigConflicts` 非空 **+5**。
- 误报：`core.symlinks` 这类平台默认差异可能被判为冲突；属“需人工确认”级别。

## D18 远程 URL 卫生

- 数据源：配置中的 `remote.*.url`。
- 扣分：URL 含内联凭据 **+15**；纯 HTTPS **不扣分**（GitHub 官方推荐 HTTPS）。
- 输出：`RemoteUrls` 已做凭据脱敏。

## D19 默认分支漂移

- 数据源：**仅当 `-CheckRemoteHead`** 时执行 `git ls-remote --symref origin HEAD`，
  独立 `-RemoteTimeoutSec`（默认 5s）。
- 扣分：`Drifted` / `RemoteUnreachable` / `RemoteTimeout` **+5**。
- 三态：默认 `NotChecked`（未联网）；`NoRemoteHead` / `InSync` / `Drifted(...)`。

## D20 标签卫生

- 数据源：D3 的 `for-each-ref` 里 `refs/tags` 的 objecttype（`tag`=annotated）。
- 不扣分，输出计数。

## D21 LFS 指针完整性（L2）

- 数据源：`git lfs status --porcelain`（未安装 LFS 时 `LFSStatus=GitLfsNotInstalled`）。
- 扣分：`LFSPointerIssues` 非空 **+10**。

## D22 子模块游离 / 未初始化

- 数据源：`git submodule status --recursive` 的 `-`（未初始化）/ `+`（漂移）前缀。
- 扣分：任一 > 0 **+8**。

## D23 仓库配置密钥

- 数据源：解析 `.git/config`（含 remote URL、include 不展开）。
- 扣分：命中 ≥1 **+15**；输出已脱敏。

## D24 index.lock 残留

- 数据源：`<gitdir>/index.lock` 是否存在。
- 扣分：`IndexLockPresent` **+10**。
- 含义：可能有中断的 git 操作；脚本只报告，绝不删除该文件。

---

## 风险分不是“结论”，只是排序

风险分用于排序与快速定位；最终判断应结合：

- `issues[]`（有哪些具体问题、严重度）；
- `dimensions[].ran`（哪些维度真的跑了）；
- `status` / `skipReason`（结论是否完整）；
- 仓库自身用途（归档库、CI 浅克隆、纯本地分支都有合理例外）。
