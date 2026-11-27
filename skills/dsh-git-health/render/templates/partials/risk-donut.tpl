{{#riskDonut}}
<section id="risk" class="block" aria-labelledby="risk-h">
  <h2 id="risk-h" class="bl">{{headline}}</h2>
  {{#hasAny}}
  <div class="chartrow">
    <div class="donut" style="background:{{donutStyle}}" role="img" aria-label="{{purpose}}">
      <div class="donut-hole">
        <span class="dtotal">{{totalText}}</span>
        <span class="dunit">个仓库</span>
      </div>
    </div>
    <ul class="legendlist">
      {{#items}}
      <li>
        <span class="badge {{cls}}"><span class="sym" aria-hidden="true">{{sym}}</span>{{label}}</span>
        <span class="lnum">{{count}}</span>
        <span class="lpct">{{pctText}}</span>
      </li>
      {{/items}}
    </ul>
  </div>
  {{/hasAny}}
  {{^hasAny}}
  <p class="none">本次没有可统计的仓库。</p>
  {{/hasAny}}
  <table class="sr-only">
    <caption>{{purpose}}</caption>
    <thead><tr><th scope="col">等级</th><th scope="col">数量</th></tr></thead>
    <tbody>{{#srRows}}<tr><td>{{label}}</td><td>{{value}}</td></tr>{{/srRows}}</tbody>
  </table>
</section>
{{/riskDonut}}
