# 只读红线、零污染与密钥处理

本 skill 的性质是**只读体检**：它能看到一切，但什么都不改。

---

## 1. 只读是怎么保证的（不是“我们小心一点”）

| 机制 | 作用 |
|---|---|
| 只用只读子命令 | `log` / `status` / `for-each-ref` / `ls-files` / `rev-parse` / `config --list` / `fsck --connectivity-only` / `ls-remote` |
| `--no-optional-locks`（Git ≥ 2.15） | 禁用会写索引的可选锁行为 |
| `GIT_OPTIONAL_LOCKS=0` | 双保险（老 Git 也能防污染） |
| 文件读取代替命令 | D12/D13/D15/D16/D18/D23/D24 直接读 `.git` 文件，连子进程都不起 |
| 不 `git remote update` / 不 `fetch` / 不 `gc` / 不 `prune` | 不产生任何对象或引用变更 |
| 不删除 `index.lock` | 只报告，删除是仓库所有者的事 |

验收里有一条硬断言 **zero-pollution**：扫描前后逐个比对
`index.lock` 是否存在、`HEAD` 哈希、`index` 的 `size:mtime`、`.git` 目录 mtime、
`git status` 输出，任一变化即失败。

## 2. 零残留

超时或异常时，`taskkill /T /F` 杀**整棵进程树**（`git` 会派生 `git-remote-https.exe`、
`ssh.exe`、`git-lfs.exe`），避免孤儿进程继续挂着凭据窗口。

验收断言 **zero-residue**：扫描结束后不得新增 `git` / `ssh` /
`git-credential-manager` / `git-remote-https` 进程。

## 3. 绝不停下来等输入

Windows 上最典型的“烂摊子”是凭据弹窗把扫描挂住。脚本显式关闭所有交互路径：

| 变量 | 值 |
|---|---|
| `GIT_TERMINAL_PROMPT` | `0` |
| `GCM_INTERACTIVE` | `never` |
| `GIT_ASKPASS` / `SSH_ASKPASS` | `echo` |
| `GIT_SSH_COMMAND` | `ssh -oBatchMode=yes -oConnectTimeout=5 -oNumberOfPasswordPrompts=0` |
| `LC_ALL` | `C`（稳定英文输出，便于解析） |

同时网络/认证类子进程的 stdin 被重定向后**立即关闭**，不继承控制台输入。
批量本地只读命令不建 stdin 管道（每次省 ~55ms）。

## 4. 权限

- 遇到 `Access Denied`：记录到跳过清单，**继续扫**，不提权；
- 不启动管理员进程、不改 ACL、不 `takeown`；
- 想让某个目录被扫到，由用户自己给权限后重跑。

## 5. 密钥与凭据

**唯一允许出现在报告里的形态：`前4***后4` + 规则名 + 文件路径。**

| 场景 | 落盘形式 |
|---|---|
| 工作区明文密钥 | `aws-access-key=AKIA***MPLE@src/config.js` |
| 私钥块 | `ssh-private-key=(pri***ock)@id_rsa` |
| `.git/config` 中的 URL 凭据 | `url内联凭据: url = https://***@example.invalid/repo.git` |
| 远程 URL 内联凭据 | `RemoteUrls` 中 `https://***@host/...` |

实现要点：

- 命中值先经 `Protect-SecretValue`（≤10 字符直接 `******`）；
- URL 走 `Protect-UrlCredential`（`://user:pass@` → `://***@`）；
- 报告字段统一 2000 字符截断，避免超长值把密钥“顺带”展开；
- 验收断言 **security.no-plaintext-secret**：JSON+HTML 全文不得出现夹具里的任何明文密钥；
  另有 `security.masked-form` 断言脱敏形态存在。

> 注意：脱敏是**防误传**，不是加密。把报告贴到公开渠道前，仍应判断“哪个仓库有密钥”本身
> 是否敏感。

## 6. 报告落点

- 默认 `<skill>/runtime/reports/<时间戳>/`（`report.json` + `skipped.json` + `report.html` + `audit-*.log`；
  包内 runtime 不可写时整体降级 `%LOCALAPPDATA%\GitHealthuntimeeports\`，`meta.locationDegraded=true`）；
- `-OutDir` 可改，但会被**自动加入排除前缀**，避免“报告被下一次扫描当成仓库”；
- 验收断言 **report.outside-worktrees**：报告目录不在任何被扫描仓库的工作区或 gitdir 内。

## 7. Agent 的处置边界

- 发现 `INDEX_LOCK`、`REPLACE_REFS`、`shallow clone`、**只报告**，不要自动“修复”；
- 发现明文密钥：提醒用户轮换，不要读取/复制密钥原文；
- 需要清理时另开任务，并让用户确认（`git branch -d`、`git gc`、`git filter-repo` 都可能改变历史）；
- 不要把报告提交进被扫描的仓库。
