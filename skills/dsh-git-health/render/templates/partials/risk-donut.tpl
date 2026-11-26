<section id="risk" class="sect" aria-labelledby="risk-h">
  <div class="sect-body">
    <h2 id="risk-h">风险分布</h2>
    {{#risk}}
    {{#hasAny}}
    <div class="stack" role="img" aria-label="{{stackAria}}">
      {{#items}}<span class="seg {{cls}}" style="width:{{widthPct}}%"></span>{{/items}}
    </div>
    <div class="rows">
      {{#items}}
      <div class="rowline">
        <span class="name"><span aria-hidden="true">{{sym}}</span> {{label}}</span>
        <span class="bar"><span class="{{cls}}" style="width:{{widthPct}}%"></span></span>
        <span class="num">{{countText}} 个 · {{pctText}}</span>
      </div>
      {{/items}}
    </div>
    <p class="note">共 {{totalText}} 个仓库 · 平均风险分 {{avgScoreText}}。判风险读这里与 JSON，不要读进程退出码。</p>
    {{/hasAny}}
    {{^hasAny}}
    <div class="empty">没有可统计的仓库。<div class="why">扫描根不存在、被全部排除，或本机没有 Git 仓库。</div></div>
    {{/hasAny}}
    {{/risk}}
  </div>
</section>
