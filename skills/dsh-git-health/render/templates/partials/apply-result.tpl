{{#apply}}
{{#hasApply}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>{{headline}}</h2>
    <span class="count">{{summaryLine}}</span>
  </summary>
  <div class="sect-body">
    <p class="lede">仅改动本地仓库，未推送；删除的内容已放入隔离区，保留 {{retentionDays}} 天。</p>
    <p class="foldline">如需整批撤销，运行 <span class="mono">{{rollbackScript}}</span>（覆盖 {{rollbackCount}} 项动作）。</p>

    {{#hasRepos}}
    <div class="tablewrap">
      <table class="data" data-detail="1">
        <caption>涉及 {{repoCount}} 个仓库的逐项结果；需人工处理的项在摘要带已有提示</caption>
        <thead>
          <tr>
            <th scope="col">仓库</th>
            <th scope="col">动作</th>
            <th scope="col">结果</th>
            <th scope="col">说明</th>
          </tr>
        </thead>
        <tbody>
          {{#flatActions}}
          <tr>
            <th scope="row" class="mono">{{repoId}}</th>
            <td>{{taskLabel}}</td>
            <td><span class="state {{stateCls}}"><span class="sym" aria-hidden="true">{{stateSym}}</span>{{stateLabel}}</span></td>
            <td>{{errorText}}{{#hasManual}} {{manualStepsText}}{{/hasManual}}</td>
          </tr>
          {{/flatActions}}
        </tbody>
      </table>
    </div>
    {{/hasRepos}}
    {{^hasRepos}}<p class="none">本次没有产生任何仓库级记录。</p>{{/hasRepos}}
  </div>
</details>
{{/hasApply}}
{{/apply}}
