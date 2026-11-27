{{#heatmap}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>{{summaryLine}}</h2>
    <span class="count">{{barCount}} 个</span>
  </summary>
  <div class="sect-body">
    {{#hasBars}}
    <div class="barchart" role="img" aria-label="{{purpose}}">
      {{#bars}}
      <div class="barrow">
        <span class="barname" title="{{aria}}"><span aria-hidden="true">{{riskSym}}</span> {{repoId}}</span>
        <span class="bartrack"><span class="barfill" style="width:{{widthPct}}%"></span></span>
        <span class="barval">{{label}}</span>
      </div>
      {{/bars}}
    </div>
    {{/hasBars}}
    {{^hasBars}}<p class="none">所有仓库都没有命中问题。</p>{{/hasBars}}
    {{#truncated}}
    <p class="foldline">只呈现问题最多的 {{barCount}} 个仓库，其余见下方仓库明细。</p>
    {{/truncated}}
    <table class="sr-only">
      <caption>{{purpose}}</caption>
      <thead><tr><th scope="col">仓库</th><th scope="col">问题数</th></tr></thead>
      <tbody>{{#srRows}}<tr><td>{{label}}</td><td>{{value}}</td></tr>{{/srRows}}</tbody>
    </table>
  </div>
</details>
{{/heatmap}}
