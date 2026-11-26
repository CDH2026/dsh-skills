{{#heatmap}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>仓库 × 维度热力矩阵</h2>
    <span class="hint">4 档强度（小块=1、中块=2、大块=3+，色块之外还有大小差异，黑白打印可判读）</span>
    <span class="count">{{shownCount}} / {{totalCount}} 个仓库</span>
  </summary>
  <div class="sect-body">
    {{#truncated}}
    <div class="bannerline">为避免横向溢出，矩阵只呈现风险分最高的 {{shownCount}} 个仓库；另有 {{hiddenCount}} 个见下方明细表。</div>
    {{/truncated}}
    {{#hasRows}}
    <div class="tablewrap">
      <table class="grid heat">
        <caption>每格是一个仓库在一个维度上的问题命中数；格内不放数字，数值由“问题合计”列承载，每格 aria-label 给出完整描述。</caption>
        <thead>
          <tr>
            <th scope="col">仓库</th>
            {{#dims}}<th scope="col" class="num">{{id}}</th>{{/dims}}
            <th scope="col" class="num">问题合计</th>
          </tr>
        </thead>
        <tbody>
          {{#rows}}
          <tr>
            <th scope="row" class="repocol" title="{{repoPath}}"><span aria-hidden="true">{{riskSym}}</span> {{repoId}}</th>
            {{#cells}}<td class="hc"><span class="dot {{dotCls}}" role="img" aria-label="{{ara}}">{{sym}}</span></td>{{/cells}}
            <td class="num">{{issueTotalText}}</td>
          </tr>
          {{/rows}}
        </tbody>
      </table>
    </div>
    <div class="legend">
      {{#legend}}<span class="item"><span class="dot {{cls}}" aria-hidden="true">{{sym}}</span>{{label}}</span>{{/legend}}
    </div>
    {{/hasRows}}
    {{^hasRows}}<div class="empty">没有可展示的仓库。<div class="why">本次没有成功诊断的仓库，或全部被跳过。</div></div>{{/hasRows}}
  </div>
</details>
{{/heatmap}}
