{{#apply}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>执行结果与补偿（apply 链路）</h2>
    <span class="hint">仓库级状态机 · before/after 快照 · 补偿与需人工清单</span>
    <span class="count">{{summaryCount}}</span>
  </summary>
  <div class="sect-body">
    {{^hasApply}}
    <div class="empty">该阶段未执行：目录内没有 apply-result-*.json。<div class="why">计划模式（未传 -Apply）不会产生这个文件；审计报告不受影响。</div></div>
    {{/hasApply}}
    {{#hasApply}}
    <div class="bannerline"><strong>仅动本地</strong>：未 push、未改工作区；删除件已入隔离区（{{#quarantine}}{{dir}}{{/quarantine}}，保留 {{#quarantine}}{{retentionDays}}{{/quarantine}} 天）。</div>

    <div class="chips">
      {{#chips}}<span class="chip c-{{tone}}">{{label}}<span class="n">{{value}}</span></span>{{/chips}}
    </div>

    <dl class="facts">
      <div><dt>runId</dt><dd>{{runId}}</dd></div>
      <div><dt>开始</dt><dd>{{startedAt}}</dd></div>
      <div><dt>结束</dt><dd>{{finishedAt}}</dd></div>
      <div><dt>退出码语义</dt><dd>{{exitCode}} · {{exitCodeText}}</dd></div>
      <div><dt>熔断</dt><dd>{{#circuitTripped}}已触发{{/circuitTripped}}{{^circuitTripped}}未触发{{/circuitTripped}}</dd></div>
      {{#rollback}}
      <div><dt>回滚脚本</dt><dd>{{script}}（{{actionCount}} 个动作）</dd></div>
      {{/rollback}}
    </dl>

    {{#hasCrash}}
    <div class="bannerline"><strong>崩溃恢复记录</strong><ul>{{#crash}}<li>{{.}}</li>{{/crash}}</ul></div>
    {{/hasCrash}}

    {{#hasRepos}}
    {{#repos}}
    <div class="repocard">
      <div class="repohead">
        <span class="rid">{{repoId}}</span>
        <span class="state {{stateCls}}"><span class="sym" aria-hidden="true">{{stateSym}}</span>{{stateLabel}}</span>
        <span class="note">补偿恢复：{{restoredText}}</span>
        {{#hasError}}<span class="err">{{errorText}}</span>{{/hasError}}
      </div>
      <div class="repobody">
        {{#hasActions}}
        <div class="tablewrap">
          <table class="data fixed">
            <caption>{{repoId}} 的动作状态与快照（before → after；长单元格裁剪显示，完整值在悬停提示与 apply-result JSON 里）</caption>
            <colgroup>
              <col class="c-14"><col class="c-10"><col class="c-auto"><col class="c-auto"><col class="c-14">
            </colgroup>
            <thead>
              <tr>
                <th scope="col">动作</th>
                <th scope="col">状态</th>
                <th scope="col" class="hide-sm">before</th>
                <th scope="col" class="hide-sm">after</th>
                <th scope="col">错误 / 人工步骤</th>
              </tr>
            </thead>
            <tbody>
              {{#actions}}
              <tr>
                <th scope="row" class="mono">{{actionId}}<div class="note">{{taskId}}</div></th>
                <td><span class="state {{stateCls}}"><span class="sym" aria-hidden="true">{{stateSym}}</span>{{stateLabel}}</span></td>
                <td class="mono hide-sm"><span class="clip" title="{{beforeText}}">{{beforeText}}</span></td>
                <td class="mono hide-sm"><span class="clip" title="{{afterText}}">{{afterText}}</span></td>
                <td class="mono"><span class="clip" title="{{errorText}} {{manualStepsText}}">{{errorText}}{{#hasManual}} {{manualStepsText}}{{/hasManual}}</span></td>
              </tr>
              {{/actions}}
            </tbody>
          </table>
        </div>
        {{/hasActions}}
        {{^hasActions}}<p class="note">该仓库没有动作。</p>{{/hasActions}}
        <p class="note">该仓库的仓库级状态：{{stateLabel}}；可回滚脚本见上方 facts。</p>
      </div>
    </div>
    {{/repos}}
    {{/hasRepos}}
    {{^hasRepos}}<p class="note">本次 apply 没有产生任何仓库级事务记录（可能没有可执行动作）。</p>{{/hasRepos}}
    {{/hasApply}}
  </div>
</details>
{{/apply}}
