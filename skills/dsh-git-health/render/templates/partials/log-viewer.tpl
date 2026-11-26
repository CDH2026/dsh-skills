{{#logs}}
<details class="sect" {{#open}}open{{/open}}>
  <summary>
    <h2>日志面板</h2>
    <span class="hint">级别徽标 = 颜色 + 符号 + 文字；Fatal/Error/Warn 默认展开，Info/Debug 默认折叠</span>
    <span class="count">{{countText}}</span>
  </summary>
  <div class="sect-body">
    {{#notWritten}}
    <div class="empty">日志未落盘（-NoLogFile）。<div class="why">本次报告只能呈现 JSON 里的结构化结论；日志面板为空是预期行为，不是错误。</div></div>
    {{/notWritten}}
    {{^notWritten}}
    {{^hasLogs}}
    <div class="empty">没有日志文件。<div class="why">检查 -LogFile/-NoLogFile 与 runtime/logs 目录权限。</div></div>
    {{/hasLogs}}
    {{#hasLogs}}
    <p class="note">共 {{totalLinesText}} 行，本次呈现 {{shownCountText}} 行（上限 {{maxLines}}）。{{#truncated}}中段 {{omittedText}} 行已省略；完整内容见 {{filesText}}。{{/truncated}}</p>
    <p class="note">来源文件：<span class="mono">{{filesText}}</span></p>
    <div class="logbox">
      {{#levelCounts}}<span class="chip {{cls}}">{{level}} <span class="n">{{countText}}</span></span> {{/levelCounts}}
      {{#groups}}
      {{#hasEntries}}
      <details class="loggroup {{levelCls}}" {{#defaultOpen}}open{{/defaultOpen}}>
        <summary><span aria-hidden="true">{{icon}}</span> {{levelLabel}} <span class="count">{{countText}} 行</span></summary>
        <ol class="loglines">
          {{#entries}}
          <li>
            <span class="t">{{time}}</span>
            <span class="{{levelCls}}" aria-hidden="true">{{levelIcon}}</span>
            <span class="m">{{message}}</span>
          </li>
          {{/entries}}
        </ol>
      </details>
      {{/hasEntries}}
      {{/groups}}
      {{#truncated}}<div class="logmore">另有 {{omittedText}} 行未展开：日志体积超限，按首 200 行 + 末若干行保留，完整内容见日志文件。</div>{{/truncated}}
    </div>
    {{/hasLogs}}
    {{/notWritten}}
  </div>
</details>
{{/logs}}
