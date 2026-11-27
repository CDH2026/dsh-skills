{{#dimBars}}
<section id="dimensions" class="block" aria-labelledby="dim-h">
  <h2 id="dim-h" class="bl">{{headline}}</h2>
  {{#hasBars}}
  <div class="barchart" role="img" aria-label="{{purpose}}">
    {{#bars}}
    <div class="barrow">
      <span class="barname" title="{{aria}}">{{name}}</span>
      <span class="bartrack"><span class="barfill" style="width:{{widthPct}}%"></span></span>
      <span class="barval">{{label}}{{#hasShare}} · {{shareText}}{{/hasShare}}</span>
    </div>
    {{/bars}}
  </div>
  {{/hasBars}}
  {{^hasBars}}<p class="none">已运行的检查维度全部未发现问题。</p>{{/hasBars}}
  {{#hasZero}}<p class="foldline">另有 {{zeroCount}} 个维度本次未发现任何问题。</p>{{/hasZero}}
  {{#hasUnrun}}<p class="foldline">有 {{unrunCount}} 个维度本次未运行（相关检查项已跳过）。</p>{{/hasUnrun}}
  <table class="sr-only">
    <caption>{{purpose}}</caption>
    <thead><tr><th scope="col">维度</th><th scope="col">命中/检查</th></tr></thead>
    <tbody>{{#srRows}}<tr><td>{{label}}</td><td>{{value}}</td></tr>{{/srRows}}</tbody>
  </table>
</section>
{{/dimBars}}
