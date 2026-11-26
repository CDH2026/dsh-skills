{{#dimensions}}
<section id="dimensions" class="sect" aria-labelledby="dim-h">
  <div class="sect-body">
    <h2 id="dim-h">维度小倍数（24 个维度，同一尺度）</h2>
    <p class="note">每格一条：命中仓库数 / 运行覆盖数（条长 = 命中率，横向可比）。已运行 {{coveredText}} / {{totalText}} 个维度。</p>
    <div class="multiples">
      {{#items}}
      <div class="multiple{{#zero}} zero{{/zero}}{{#unrun}} unrun{{/unrun}}" title="{{aria}}">
        <div class="head">
          <span class="id">{{id}}</span>
          <span class="nm">{{name}}</span>
          <span class="val">{{hitsText}}/{{coveredText}}</span>
        </div>
        <div class="bar" role="img" aria-label="{{aria}}"><span style="width:{{widthPct}}%"></span></div>
        <div class="note">{{rateText}} 命中率 · {{phase}}</div>
      </div>
      {{/items}}
    </div>
    {{#hasUncovered}}
    <div class="bannerline">
      <strong>有 {{uncoveredCount}} 个维度本次未运行</strong>
      <ul>
        {{#uncovered}}<li>{{id}} {{name}}</li>{{/uncovered}}
      </ul>
    </div>
    {{/hasUncovered}}
  </div>
</section>
{{/dimensions}}
