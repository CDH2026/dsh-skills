{{#repos}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>{{headline}}</h2>
    <span class="count">{{countText}} 个</span>
  </summary>
  <div class="sect-body">
    {{#hasRows}}
    <div class="tablewrap">
      <table class="data" data-detail="1">
        <caption>{{purpose}}</caption>
        <thead>
          <tr>
            <th scope="col">仓库</th>
            <th scope="col">风险</th>
            <th scope="col" class="num">分数</th>
            <th scope="col" class="num">问题</th>
            <th scope="col" class="hide-sm">检查</th>
            <th scope="col" class="hide-sm">耗时</th>
          </tr>
        </thead>
        <tbody>
          {{#rows}}
          <tr>
            <th scope="row">
              <details class="sub">
                <summary>{{name}}</summary>
                <div class="path">{{path}}</div>
                <div class="note">{{cacheText}} · 检查范围 {{dimsRunText}} · {{statusLabel}}</div>
                {{#hasIssues}}
                <ul class="issueul">
                  {{#issues}}<li><span class="badge {{severityCls}}"><span class="sym" aria-hidden="true">{{severitySym}}</span>{{severityLabel}}</span> <span class="dimno">{{dimension}}</span> {{message}}</li>{{/issues}}
                </ul>
                {{/hasIssues}}
                {{^hasIssues}}<p class="note">本次没有命中任何问题。</p>{{/hasIssues}}
                {{#hasWarnings}}<p class="note">{{#warnings}}<span class="mono">{{.}}</span> {{/warnings}}</p>{{/hasWarnings}}
                {{#hasErrors}}<p class="note errtext">{{#errors}}<span class="mono">{{.}}</span> {{/errors}}</p>{{/hasErrors}}
                {{#skipReason}}<p class="note">未能检查的原因：{{skipReason}}</p>{{/skipReason}}
              </details>
            </th>
            <td><span class="badge {{riskCls}}"><span class="sym" aria-hidden="true">{{riskSym}}</span>{{riskLabel}}</span></td>
            <td class="num">{{score}}</td>
            <td class="num">{{issueCountText}}</td>
            <td class="hide-sm"><span class="badge {{statusCls}}"><span class="sym" aria-hidden="true">{{statusSym}}</span>{{statusLabel}}</span></td>
            <td class="num hide-sm">{{elapsedText}}</td>
          </tr>
          {{/rows}}
        </tbody>
      </table>
    </div>
    {{/hasRows}}
    {{^hasRows}}<p class="none">本次没有检查结果。</p>{{/hasRows}}
  </div>
</details>
{{/repos}}
