{{#cleanup}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>清理计划（agent 选择视图）</h2>
    <span class="hint">T1/T2/T3 分档 · 已启用项打勾 · 被否决项删除线灰显</span>
    <span class="count">{{headlineCount}}</span>
  </summary>
  <div class="sect-body">
    {{^hasPlan}}
    <div class="empty">该阶段未执行：目录内没有 plan-*.json。<div class="why">先跑 scripts/git-clean.ps1 -ResultsFile &lt;report.json&gt; 生成计划；未执行不影响审计报告。</div></div>
    {{/hasPlan}}
    {{#hasPlan}}
    <dl class="facts">
      <div><dt>计划文件</dt><dd>{{planFile}}</dd></div>
      <div><dt>生成时间</dt><dd>{{generatedAt}}</dd></div>
      <div><dt>策略档位</dt><dd>{{tierText}}</dd></div>
      <div><dt>运行模式</dt><dd>{{dryRunText}}</dd></div>
      {{#totals}}
      <div><dt>可回滚动作</dt><dd>{{undoable}}</dd></div>
      <div><dt>需人工动作</dt><dd>{{manualRequired}}</dd></div>
      {{/totals}}
      <div><dt>隔离区</dt><dd>{{quarantineDir}}</dd></div>
      <div><dt>保留天数</dt><dd>{{retentionDays}}</dd></div>
    </dl>

    {{#hasBatches}}
    {{#batches}}
    <div class="tier {{tierCls}}{{^enabled}} rejected{{/enabled}}">
      <div class="tierhead">
        <span class="sym" aria-hidden="true">{{sym}}</span>
        <span class="task">{{taskId}}</span>
        <span class="badge {{tierCls}}">{{tierLabel}}</span>
        <span class="desc">{{summary}}</span>
        <span class="count">{{actionCountText}} 个动作 · {{enabledText}}</span>
      </div>
      <div class="tierbody">
        {{#hasActions}}
        <div class="tablewrap">
          <table class="data fixed">
            <caption>{{taskId}} 的逐仓库动作（before 快照来自计划时刻；长单元格用省略号裁剪，完整值在悬停提示里）</caption>
            <colgroup>
              <col class="c-12"><col class="c-12"><col class="c-auto">
              <col class="c-14"><col class="c-8"><col class="c-8">
            </colgroup>
            <thead>
              <tr>
                <th scope="col">动作</th>
                <th scope="col">仓库</th>
                <th scope="col">命令</th>
                <th scope="col" class="hide-sm">before</th>
                <th scope="col" class="hide-sm">回滚</th>
                <th scope="col" class="hide-sm">风险</th>
              </tr>
            </thead>
            <tbody>
              {{#actions}}
              <tr>
                <th scope="row" class="mono">{{actionId}}</th>
                <td class="mono" title="{{repo}}">{{repoId}}</td>
                <td class="mono"><span class="clip" title="{{commandsText}}">{{commandsText}}</span></td>
                <td class="mono hide-sm"><span class="clip" title="{{beforeText}}">{{beforeText}}</span></td>
                <td class="hide-sm">{{undoableLabel}}{{#requiresHuman}} · 需人工{{/requiresHuman}}</td>
                <td class="hide-sm num">{{riskText}}</td>
              </tr>
              {{/actions}}
            </tbody>
          </table>
        </div>
        {{/hasActions}}
        {{^hasActions}}<p class="note">该批次没有可执行动作。</p>{{/hasActions}}
      </div>
    </div>
    {{/batches}}
    {{/hasBatches}}
    {{^hasBatches}}<p class="note">本次策略下没有任何可执行动作（组件不适用 / 全部被 tier 门禁否决）。</p>{{/hasBatches}}

    {{#hasRejected}}
    <h3>被否决的组件（{{rejectedCount}}）</h3>
    <div class="tablewrap">
      <table class="data">
        <caption>这些组件没有进入计划：原因来自 tier 门禁或能力门禁。</caption>
        <thead><tr><th scope="col">组件</th><th scope="col">否决原因</th></tr></thead>
        <tbody>
          {{#rejected}}<tr><td class="mono" style="text-decoration:line-through">{{taskId}}</td><td>{{reason}}</td></tr>{{/rejected}}
        </tbody>
      </table>
    </div>
    {{/hasRejected}}
    {{/hasPlan}}
  </div>
</details>
{{/cleanup}}
