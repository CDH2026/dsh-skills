# 运行时降级矩阵

脚本会在启动横幅打印一次，并把同一批事实写进 `meta.degradations`（`{code, detail}`）。
机器判读看 JSON，不要解析横幅文本。

`meta.degradations` 可能出现的 code：

| code | 触发条件 | 影响 | 报告中的表现 |
|---|---|---|---|
| `GIT_BELOW_2_15` | `git --version` < 2.15 | 不能注入 `--no-optional-locks`，只靠 `GIT_OPTIONAL_LOCKS=0` | `meta.git.noOptionalLocks=false` |
| `PS51_NO_LONGPATH` | 宿主为 Windows PowerShell 5.1 | 不支持 >260 深路径；深路径仓库可能被跳过或报错 | `meta.runtime.isPwsh=false`、`meta.runtime.longPaths=false` |
| `PS51_HOST` | 宿主为 5.1（提示性） | 启动更慢、无分层编译 | 同上 |
| `REMOTE_CHECK_OFF` | 未传 `-CheckRemoteHead` | D19 不联网 | `DefaultBranchDrift="NotChecked"`、`meta.network.remoteCheckEnabled=false` |
| `DISCOVERY_TRUNCATED` | 遍历目录数达 `-MaxScanDirs`（默认 300000） | 发现阶段被截断，可能存在未扫到的仓库 | `meta.discovery.truncated=true` |

## 0. 日志与清理侧降级（2.0.0 新增）

| 场景 | 影响 | 报告中如何体现 |
|---|---|---|
| 包内 `logs/` 不可写 | 日志降级到 `%TEMP%\GitHealth\logs\` | `meta.logDegraded=true`；控制台 WARN 一次；首行日志写明降级原因 |
| 完全无法落盘（连 TEMP 都不可写） | 仅控制台输出，无日志文件 | 控制台 WARN 一次；`meta.logDir=null` |
| 未装 git-lfs | `LfsFetch` 组件判定不适用，不报错 | `cleanup-plan.json` 中该组件无动作（不进 `batches`） |
| `core.hooksPath` 指向仓库外 | `QuarantineHooks` **拒绝处理**（绝不越界） | 该组件对该仓库不适用 |
| 磁盘只读 / 权限不足 | 清理动作失败 → 该仓库逆序补偿 → `state=compensated`；其他仓库继续 | `apply-result.json` 的 `error.code=EACCES` |
| 熔断触发（连续 N 仓库环境类失败） | 停止调度 | `apply-result.json` 的 `circuitTripped=true`，退出码 3 |
| `index.lock` 龄期不足 `-MinIndexLockAgeMin` | `IndexLockRemove` 拒绝执行 | 该动作 `state=skipped_locked`，锁文件保留 |


---

## 1. PowerShell 版本

| | PS 5.1 | PS 7 |
|---|---|---|
| 长路径 >260 | 不支持（`powershell.exe` manifest 未声明 longPathAware） | 支持（需 OS `LongPathsEnabled=1`） |
| 启动 / JIT | 慢 | 快 2–5 倍 |
| `ProcessStartInfo.ArgumentList` | 无（脚本内部用转义字符串） | 有 |
| 并发 | Runspace 池 | Runspace 池（同一实现） |

处置：用入口 `scripts/git-health.ps1`，5.1 下检测到 `pwsh` 会自动重入；
`-NoReenter` 可强制当前宿主。深路径仓库漏扫时优先切 pwsh，而不是放宽 `-MaxDepth`。

## 2. Git 版本

- `< 2.15`：不注入 `--no-optional-locks`，横幅告警；防污染仍由 `GIT_OPTIONAL_LOCKS=0` 保证。
- 老版本可能不支持部分命令（如 `git replace` 等已改为文件读取，不再依赖）。

## 3. 离线 / 内网 Git 服务器

- D19 默认关闭，全盘扫描**不发起任何网络请求**；
- 显式 `-CheckRemoteHead` 时，失败会变成 `RemoteUnreachable` / `RemoteTimeout`（各 +5 分），
  而不是挂起：`-RemoteTimeoutSec` 默认 5s，且已切断凭据 GUI
  （`GCM_INTERACTIVE=never`、`GIT_ASKPASS=echo`、`SSH_ASKPASS=echo`、`GIT_SSH_COMMAND=...BatchMode=yes`）。

## 4. 权限受限

- `Access Denied` 的目录/仓库静默进入跳过清单：`meta.skippedPaths[]` 或仓库级
  `status="skipped"` + `skipReason`；
- **绝不提权**（不 `runas`、不改 ACL）；
- 断点续扫：换一个有权限的路径重跑即可，扫描本身无状态。

## 5. 扫描规模

| 参数 | 默认 | 何时调整 |
|---|---|---|
| `-MaxScanDirs` | 300000 | 确实需要更全的覆盖时调大；注意会明显变慢 |
| `-MaxDepth` | 0（不限） | 只想扫浅层仓库时设为 3–5 |
| `-MaxConcurrency` | `min(4, CPU)` | 4 核机器保持默认；机械盘可降到 2 |
| `-TimeoutSec` | 20 | 网络盘/慢盘可调大 |
| `-RepoTimeoutSec` | 120 | 超大仓库调大 |
| `-FsckTimeoutSec` | 120 | L2 fsck 用 |

截断时一定会在 `meta.discovery.truncated` 与 `meta.degradations` 里体现，
**不会只打日志**。

## 6. 增量缓存

- 默认开启（`-NoCache` 关闭）：键为仓库路径，指纹为 `HEAD` + `.git/index` mtime；
- 仅当上次 `riskLevel=Low` 且指纹未变、未显式 `-L2`、未开 `-CheckRemoteHead` 时命中；
- 命中仓库：`fromCache=true`、`dimensionsRun="L1(cache)"`、`elapsedMs=0`；
- 缓存在 `%LOCALAPPDATA%\GitHealthCache\index.json`，可随时删除；
- 显式 `-L2` 时**不走缓存**（避免拿 L1 结果冒充 L2）。

## 7. 常见“结果不对”的排查顺序

1. 看 `meta.degradations`：有没有 `PS51_NO_LONGPATH` / `GIT_BELOW_2_15` / `DISCOVERY_TRUNCATED`；
2. 看 `meta.discovery`：`scannedDirs` 是否接近 `maxScanDirs`；
3. 看 `summary.failedCount` 与 `status="partial"` 的仓库；
4. 看 `meta.skippedPaths`：目标仓库是不是被权限跳过；
5. 看 `dimensions[].ran`：是不是压根没跑 L2；
6. 最后才怀疑规则判定（对照 [dimensions.md](dimensions.md) 的误报说明）。
