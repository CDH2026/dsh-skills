# 样例报告（审计 + 计划 + 执行 + 日志，四条链路都有真实内容）

用 `tests/Build-Fixtures.ps1` 造的故障注入夹具跑出来的**真实产物**，不是手写示例。

| 文件 | 是什么 |
|---|---|
| [`sample-report.html`](sample-report.html) | **人面报告**：双击即可离线打开，单文件、零 JS、零外部请求 |
| [`sample-report.json`](sample-report.json) | 机器面诊断结果（含 `meta.htmlReport` 状态块） |
| [`sample-plan.json`](sample-plan.json) | 清理计划（风险分档、before 快照、可回滚标记） |
| [`sample-apply-result.json`](sample-apply-result.json) | 执行结果（仓库级状态机、补偿、`manual_required`） |
| [`sample-apply.log`](sample-apply.log) | 清理运行日志（逐行原文只在这里） |

## 打开 HTML 先看这四块

1. **摘要带**（首屏，不用滚动）——一句话结论 + 6 张数字卡 + 扫描根 + 状态行；
2. **待办**——需要你处理的事项，带「为什么会这样」和「建议动作」；
3. **三张图**——风险构成（环形）、维度命中（横向条形）、执行结果（环形）；
4. **折叠区**——仓库明细、清理计划、执行结果明细、日志聚合，按需展开。

每个折叠区在收起状态下也有一行带数字的摘要，不展开也知道里面有多少条。

## 对比机器面

同一份数据在 JSON 里是完整的：绝对路径、before/after 快照、逐行日志、
全部字段都在。**人面为了可读做了聚合与裁剪，但它不削减数据** ——
只是把「对人冗余、对 agent 必要」的东西留在了 JSON 与 `.log` 里。

> 夹具仓库本身含**伪造的**密钥样本（gitleaks 官方测试向量），
> 用于验证脱敏链路；报告里它们只以 `前4***后4` 形式出现。
