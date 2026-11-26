<header class="banner" role="banner">
  {{#banner}}
  <h1>Git 仓库健康诊断报告</h1>
  <p class="sub">{{rootsText}} · 诊断与渲染合计 {{elapsedText}} 秒 · 人面与机器面同源</p>
  <dl class="facts">
    <div><dt>运行环境</dt><dd>{{runtimeText}}</dd></div>
    <div><dt>Git</dt><dd>{{gitText}}</dd></div>
    <div><dt>长路径</dt><dd>{{longPathsText}}</dd></div>
    <div><dt>并发模型</dt><dd>Runspace × {{concurrencyText}}</dd></div>
    <div><dt>编码</dt><dd>{{encodingText}}</dd></div>
    <div><dt>网络比对</dt><dd>{{remoteText}}</dd></div>
  </dl>

  {{#html}}
  <div class="status-line {{cls}}">
    <span class="sym" aria-hidden="true">{{icon}}</span>
    <span class="txt">HTML 人面报告：{{statusText}}</span>
    <span class="meta">status={{status}} · reason={{reason}} · 解释器 {{interpreter}} {{interpreterVersion}} · 引擎 {{engine}} · 耗时 {{durationText}} · 模板指纹 {{fingerprint}}</span>
  </div>
  {{#warn}}
  <p class="note">本次人面报告不是 ok。机器面（JSON / 日志）仍然完整；HTML 缺失或失败不代表诊断失败（调用方契约 A19）。</p>
  {{/warn}}
  {{/html}}

  {{#hasDegradations}}
  <div class="bannerline">
    <strong>降级项（{{degradationCount}}）</strong>
    <ul>
      {{#degradations}}<li><span aria-hidden="true">{{sym}}</span> <code>{{code}}</code> — {{detail}}</li>{{/degradations}}
    </ul>
  </div>
  {{/hasDegradations}}
  {{/banner}}
</header>
