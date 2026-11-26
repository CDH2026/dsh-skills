<section id="kpi" class="sect" aria-labelledby="kpi-h">
  <div class="sect-body">
    <h2 id="kpi-h">概览（KPI）</h2>
    <div class="kpis">
      {{#kpis}}
      <div class="kpi t-{{tone}}">
        <div class="label"><span aria-hidden="true">{{icon}}</span> {{label}}</div>
        <div class="value" data-kpi="{{dataKpi}}">{{value}}<span class="unit">{{unit}}</span></div>
        <div class="hint">{{hint}}</div>
      </div>
      {{/kpis}}
    </div>
    {{^hasReport}}
    <div class="empty">本次没有 report.json（审计阶段未执行或目录不对）。<div class="why">其它阶段（清理计划 / 执行结果 / 日志）若存在仍会照常呈现。</div></div>
    {{/hasReport}}
    {{#hasReportError}}
    <div class="empty">report.json 解析失败：{{reportError}}<div class="why">检查文件是否被截断；重新跑一次诊断即可。</div></div>
    {{/hasReportError}}
  </div>
</section>
