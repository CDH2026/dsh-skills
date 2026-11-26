{{#skipped}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>跳过清单</h2>
    <span class="hint">无权限 / 损坏 / 非 Git 目录；跳过不影响退出码</span>
    <span class="count">{{countText}}</span>
  </summary>
  <div class="sect-body">
    {{#hasReasons}}
    <div class="chips">
      {{#reasons}}<span class="chip">{{reason}}<span class="n">{{count}}</span></span>{{/reasons}}
    </div>
    {{/hasReasons}}
    {{#hasItems}}
    <div class="tablewrap">
      <table class="data">
        <caption>逐项跳过原因（来自 skipped.json，与 report.json 同源）</caption>
        <thead><tr><th scope="col">路径</th><th scope="col">原因</th><th scope="col" class="hide-sm">类型</th></tr></thead>
        <tbody>
          {{#items}}<tr><td class="path">{{path}}</td><td>{{reason}}</td><td class="hide-sm">{{kind}}</td></tr>{{/items}}
        </tbody>
      </table>
    </div>
    {{/hasItems}}
    {{^hasItems}}<div class="empty">没有跳过项。<div class="why">所有发现的仓库都参与了诊断。</div></div>{{/hasItems}}
  </div>
</details>
{{/skipped}}
