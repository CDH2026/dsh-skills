{{#repos}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>仓库明细</h2>
    <span class="hint">按风险分降序；点仓库名展开问题清单（每条问题都带维度号）</span>
    <span class="count">{{countText}} 个仓库</span>
  </summary>
  <div class="sect-body">
    {{#hasRows}}
    <div class="tablewrap">
      <table class="data">
        <caption>仓库风险与问题明细；跳过的仓库不参与评分。</caption>
        <thead>
          <tr>
            <th scope="col">仓库</th>
            <th scope="col">风险</th>
            <th scope="col" class="num">分数</th>
            <th scope="col" class="num">问题</th>
            <th scope="col" class="hide-sm">维度</th>
            <th scope="col" class="hide-sm">状态</th>
            <th scope="col" class="num hide-sm">耗时</th>
          </tr>
        </thead>
        <tbody>
          {{#rows}}
          <tr>
            <th scope="row">
              <details class="sub">
                <summary>{{name}}</summary>
                <div class="path">{{path}}</div>
                <div class="note">{{cacheText}} · {{dimsRunText}} · {{statusLabel}}</div>
                {{#hasIssues}}
                <ul>
                  {{#issues}}<li><span class="badge {{severityCls}}" aria-hidden="true">{{severitySym}}</span> <span class="mono">{{dimension}} {{code}}</span> — {{message}}</li>{{/issues}}
                </ul>
                {{/hasIssues}}
                {{^hasIssues}}<p class="note">本次没有命中任何问题。</p>{{/hasIssues}}
                {{#hasWarnings}}<p class="note">{{#warnings}}<span class="mono">{{.}}</span> {{/warnings}}</p>{{/hasWarnings}}
                {{#hasErrors}}<p class="note">{{#errors}}<span class="mono">{{.}}</span> {{/errors}}</p>{{/hasErrors}}
                {{#skipReason}}<p class="note">跳过原因：{{skipReason}}</p>{{/skipReason}}
              </details>
            </th>
            <td><span class="badge {{riskCls}}"><span class="sym" aria-hidden="true">{{riskSym}}</span>{{riskLabel}}</span></td>
            <td class="num">{{score}}</td>
            <td class="num">{{issueCountText}}</td>
            <td class="hide-sm mono">{{dimsRunText}}</td>
            <td class="hide-sm"><span class="badge {{statusCls}}"><span class="sym" aria-hidden="true">{{statusSym}}</span>{{statusLabel}}</span></td>
            <td class="num hide-sm">{{elapsedText}}</td>
          </tr>
          {{/rows}}
        </tbody>
      </table>
    </div>
    {{/hasRows}}
    {{^hasRows}}<div class="empty">没有诊断结果。<div class="why">检查扫描根是否存在、是否有 Git 仓库。</div></div>{{/hasRows}}
  </div>
</details>
{{/repos}}
