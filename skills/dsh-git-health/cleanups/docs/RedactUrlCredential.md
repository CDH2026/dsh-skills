# RedactUrlCredential · 移除远程 URL 内联凭据

| 项 | 值 |
|---|---|
| Tier | T2（需快照兜底） |
| 关联维度 | D7 凭据泄露 / D17 配置 |
| requiresCapabilities | 无 |
| 顺序 | 90 |

## 治什么病

`.git/config` 里 `remote.origin.url = https://user:token@host/repo.git`。
内联凭据是**明文**，任何能读该目录的进程、备份工具或误提交都能直接拿走。

## 判定依据（只读）

```
git config --local --get-regexp ^remote\..*\.url$
```

URL 形如 `scheme://<userinfo>@host` 且 userinfo 非空即命中。
`userinfo` 含 `:`（`user:pass`）或看起来不像主机名时判定为凭据。

## 执行

```
git config --local --replace-all remote.origin.url https://host/repo.git
```

改写前**必须**先把原文备份进隔离区（`urlcredential-<actionId>.backup.json`）。
备份失败则拒绝改写——绝不在没有退路的情况下动凭据。

## 脱敏红线（任务书 6.4 红线 3）

| 位置 | 内容 |
|---|---|
| 隔离区 backup.json | 原文（补偿需要精确还原） |
| plan / apply-result / HTML / 日志 | **只有** `https://***@host` |

验收项 `clean.urlcred-redact` 会断言 plan 与 apply-result 中不含凭据明文。

## 补偿

从隔离区读回原文，`git config --replace-all` 精确还原。当前值已等于原文则 `noop`（幂等）。