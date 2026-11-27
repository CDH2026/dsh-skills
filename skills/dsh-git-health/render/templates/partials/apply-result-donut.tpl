{{#applyDonut}}
<section id="applydonut" class="block" aria-labelledby="ad-h">
  <h2 id="ad-h" class="bl">{{headline}}</h2>
  {{#hasAny}}
  <div class="chartrow">
    <div class="donut small" style="background:{{donutStyle}}" role="img" aria-label="{{purpose}}">
      <div class="donut-hole">
        <span class="dtotal">{{committedText}}</span>
        <span class="dunit">项已生效</span>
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
  <p class="none">{{headline}}</p>
  {{/hasAny}}
  <table class="sr-only">
    <caption>{{purpose}}</caption>
    <thead><tr><th scope="col">结果</th><th scope="col">数量</th></tr></thead>
    <tbody>{{#srRows}}<tr><td>{{label}}</td><td>{{value}}</td></tr>{{/srRows}}</tbody>
  </table>
</section>
{{/applyDonut}}
