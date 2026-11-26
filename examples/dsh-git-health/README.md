# 样例报告（审计 + 计划 + 执行 + 日志，四条链路都有真实内容）

用 `tests/Build-Fixtures.ps1` 造的故障注入夹具跑出来的**真实产物**，不是手写示例。

| 文件 | 是什么 |
|---|---|
| [`sample-report.html`](sample-report.html) | **人面报告**：双击即可离线打开，单文件、零 JS、零外部请求 |
| [`sample-report.json`](sample-report.json) | 机器面诊断结果（含 `meta.htmlReport` 状态块） |
| [`sample-plan.json`](sample-plan.json) | 清理计划（T1/T2 分档、before 快照、可回滚标记） |
| [`sample-apply-result.json`](sample-apply-result.json) | 执行结果（仓库级状态机、补偿、`manual_required`） |
| [`sample-apply.log`](sample-apply.log) | 清理运行日志（级别 + scope + 脱敏后的消息） |

夹具覆盖：损坏 `.git`、半截 clone、无 upstream / upstream gone、已合并未删除分支、
中文+空格+`&` 路径、含密钥文件、裸仓库、不可达 submodule、`index.lock`、深路径（>260）。

打开 `sample-report.html` 可以直接看到：

- 顶部运行环境横幅 + HTML 生成状态（`status=ok, engine=builtin-mustache, templateFingerprint=…`）
- 8 张 KPI 卡、风险分布、24 维度小倍数、仓库 × 维度热力矩阵
- **清理计划**（5 个动作，T1/T2 分档）
- **执行结果**（4 个仓库、5 个动作、1 个失败并补偿）
- **日志面板**（Fatal/Error/Warn 展开，Info/Debug 折叠）
- 跳过清单与错误补救建议

> 夹具仓库本身含**伪造的**密钥样本（`AKIAIOSFODNN7EXAMPLE` 等 gitleaks 官方测试向量），
> 用于验证脱敏链路；报告里它们只以 `前4***后4` 形式出现。
