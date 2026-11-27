{{#logs}}
{{^notWritten}}
{{#hasLogs}}
{{#logBar}}
<section id="logs" class="block" aria-labelledby="logs-h">
  <h2 id="logs-h" class="bl">{{headline}}</h2>
  <div class="levelbar" role="img" aria-label="{{purpose}}">
    {{#segments}}
    <span class="lvseg {{cls}}" style="flex:{{count}} 0 0" title="{{label}} {{countText}} 行"></span>
    {{/segments}}
  </div>
  <ul class="legendlist inline">
    {{#segments}}
    <li><span class="chip {{cls}}"><span aria-hidden="true">{{icon}}</span> {{label}}</span>
      <span class="lnum">{{countText}}</span><span class="lpct">{{pctText}}</span></li>
    {{/segments}}
  </ul>
  <table class="sr-only">
    <caption>{{purpose}}</caption>
    <thead><tr><th scope="col">级别</th><th scope="col">数量</th></tr></thead>
    <tbody>{{#srRows}}<tr><td>{{label}}</td><td>{{value}}</td></tr>{{/srRows}}</tbody>
  </table>
</section>
{{/logBar}}

<details class="sect">
  <summary>
    <h2>哪些问题在反复出现</h2>
    <span class="count">{{kindCountText}} 类</span>
  </summary>
  <div class="sect-body">
    {{#hasAggregates}}
    <div class="tablewrap">
      <table class="data" data-detail="1">
        <caption>同类问题已按类型合并计数；逐行原文见同目录的日志文件</caption>
        <thead>
          <tr>
            <th scope="col">级别</th>
            <th scope="col">问题</th>
            <th scope="col" class="num">次数</th>
          </tr>
        </thead>
        <tbody>
          {{#aggregates}}
          <tr>
            <td><span class="chip {{cls}}"><span aria-hidden="true">{{icon}}</span> {{label}}</span></td>
            <td class="clipwrap">{{message}}</td>
            <td class="num">{{countText}}</td>
          </tr>
          {{/aggregates}}
        </tbody>
      </table>
    </div>
    <p class="foldline">共 {{totalLinesText}} 行日志，已按类型合并为 {{kindCountText}} 类；逐行原文不在此展示，完整内容见同目录日志文件。</p>
    {{/hasAggregates}}
    {{^hasAggregates}}
    <p class="none">没有任何错误或警告，日志无需细看。</p>
    <p class="foldline">共 {{totalLinesText}} 行日志，完整内容见同目录日志文件。</p>
    {{/hasAggregates}}
  </div>
</details>
{{/hasLogs}}
{{^hasLogs}}
<section class="block"><p class="none">本次没有日志记录。</p></section>
{{/hasLogs}}
{{/notWritten}}
{{#notWritten}}
<section class="block"><p class="none">本次运行没有写日志文件，因此没有日志内容可看。</p></section>
{{/notWritten}}
{{/logs}}
