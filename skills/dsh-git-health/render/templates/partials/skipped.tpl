{{#skipped}}
{{#hasItems}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>{{summaryLine}}</h2>
    <span class="count">{{countText}} 项</span>
  </summary>
  <div class="sect-body">
    <div class="tablewrap">
      <table class="data">
        <caption>这些位置没有被检查，因此不在上面的统计里</caption>
        <thead><tr><th scope="col">位置</th><th scope="col">原因</th></tr></thead>
        <tbody>
          {{#items}}<tr><td class="path">{{path}}</td><td>{{reason}}</td></tr>{{/items}}
        </tbody>
      </table>
    </div>
  </div>
</details>
{{/hasItems}}
{{/skipped}}
