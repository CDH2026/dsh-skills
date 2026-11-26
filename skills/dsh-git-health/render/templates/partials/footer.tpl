{{#footer}}
<footer class="foot" role="contentinfo">
  <dl>
    <dt>模板指纹</dt><dd>{{fingerprint}}</dd>
    <dt>退出码</dt><dd>{{exitCode}}（{{exitCodeReason}}）</dd>
    <dt>生成时间</dt><dd>{{generatedAt}}</dd>
    <dt>脚本版本</dt><dd>{{scriptVersion}} · schema {{schemaVersion}}</dd>
    <dt>交付物</dt><dd>{{artefact}}（单文件、离线可开、零外部请求、零 JS）</dd>
  </dl>
  <div class="legend">
    <span><strong>图例：</strong></span>
    {{#legend}}<span class="item"><span class="badge {{cls}}"><span class="sym" aria-hidden="true">{{sym}}</span>{{label}}</span></span>{{/legend}}
  </div>
  <p class="note">{{kpiNote}}</p>
  <p class="note">美术硬指标：正文对比度 ≥7:1、次级 ≥4.5:1、非文本图形 ≥3:1（WCAG 2.1 SC 1.4.3 / 1.4.11，实测见 tools/contrast-spec.json）。装饰分隔线不受 3:1 约束（SC 1.4.11 只约束承载识别信息的图形）。</p>
</footer>
{{/footer}}
