{{#cleanup}}
{{#hasPlan}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>{{headline}}</h2>
    <span class="count">{{summaryLine}}</span>
  </summary>
  <div class="sect-body">
    <p class="lede">共 {{actionText}} 项动作，其中 {{undoableText}} 项可回滚，{{manualText}} 项需人工确认。</p>
    {{#hasBatches}}
    <div class="tablewrap">
      <table class="data" data-detail="1">
        <caption>按风险等级分组的逐仓库动作；风险等级决定是否需要显式授权</caption>
        <thead>
          <tr>
            <th scope="col">仓库</th>
            <th scope="col">动作</th>
            <th scope="col" class="hide-sm">风险</th>
            <th scope="col" class="hide-sm">回滚</th>
            <th scope="col" class="hide-sm num">风险变化</th>
          </tr>
        </thead>
        <tbody>
          {{#actions}}
          <tr>
            <th scope="row" class="mono">{{repoId}}</th>
            <td>{{taskLabel}}</td>
            <td class="hide-sm"><span class="badge {{tierCls}}">{{tierLabel}}</span></td>
            <td class="hide-sm">{{undoableLabel}}</td>
            <td class="hide-sm num">{{riskText}}</td>
          </tr>
          {{/actions}}
        </tbody>
      </table>
    </div>
    {{/hasBatches}}
    {{^hasBatches}}<p class="none">本次策略下没有任何可执行动作。</p>{{/hasBatches}}
    {{#hasRejected}}
    <p class="foldline">另有 {{rejectedText}} 类动作本次未批准（风险等级超出授权范围）。</p>
    {{/hasRejected}}
  </div>
</details>
{{/hasPlan}}
{{/cleanup}}
