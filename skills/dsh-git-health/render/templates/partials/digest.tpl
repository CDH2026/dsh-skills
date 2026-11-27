{{#digest}}
<header class="digest" role="banner">
  <div class="verdict {{verdictTone}}">
    <span class="vicon" aria-hidden="true">{{verdictIcon}}</span>
    <p class="vtext">{{verdict}}</p>
  </div>

  <div class="cards">
    {{#cards}}
    <div class="card t-{{tone}}">
      <div class="clabel"><span aria-hidden="true">{{icon}}</span> {{label}}</div>
      <div class="cvalue" data-kpi="{{dataKpi}}">{{value}}<span class="cunit">{{unit}}</span></div>
    </div>
    {{/cards}}
  </div>

  <div class="factsline">
    <span class="fact"><span class="fk">{{scanRootLabel}}</span> <span class="fv">{{scanRoot}}</span></span>
    {{#hasCleanupLine}}<span class="fact">{{cleanupLine}}</span>{{/hasCleanupLine}}
    <span class="fact">{{statusLine}}</span>
  </div>
</header>

<section class="todo {{#hasTodo}}has{{/hasTodo}}" aria-labelledby="todo-h">
  <h2 id="todo-h" class="bl">{{todoHeadline}}</h2>
  {{#hasTodo}}
  <ul class="todolist">
    {{#todo}}
    <li class="todoitem">
      <span class="badge {{badgeCls}}"><span class="sym" aria-hidden="true">{{badgeSym}}</span>{{badgeLabel}}</span>
      <span class="twhat">{{what}}</span>
      <span class="trepo">{{repo}}</span>
      <span class="twhy">{{why}}</span>
      <span class="taction">建议：{{action}}</span>
    </li>
    {{/todo}}
  </ul>
  {{#hasTodoRest}}
  <p class="more">另有 {{todoRestText}} 项，见下方「执行结果」明细。</p>
  {{/hasTodoRest}}
  {{/hasTodo}}
  {{^hasTodo}}<p class="none">没有任何事项需要你介入。</p>{{/hasTodo}}
</section>
{{/digest}}
