{{#errors}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>错误与补救建议</h2>
    <span class="hint">每条都给出「发生了什么 + 建议动作」（可用性启发式 #9）</span>
    <span class="count">{{countText}}</span>
  </summary>
  <div class="sect-body">
    {{#hasErrors}}
    {{#items}}
    <div class="bannerline" style="border-left-color:var(--{{cls}})">
      <strong><span aria-hidden="true">{{sym}}</span> {{title}}</strong>
      <div>{{detail}}</div>
      <div class="note"><strong>建议：</strong>{{suggestion}}</div>
    </div>
    {{/items}}
    {{/hasErrors}}
    {{^hasErrors}}<p class="note">没有降级或失败项。</p>{{/hasErrors}}
  </div>
</details>
{{/errors}}
