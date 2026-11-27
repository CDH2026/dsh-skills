<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>{{pageTitle}}</title>
<style>
{{{themeCss}}}
</style>
</head>
<body>
<a class="skip-link" href="#main">跳到主要内容</a>

<div class="topbar no-print">
  <span class="brand">Git 仓库健康诊断</span>
  <div class="theme-switch" role="group" aria-label="主题切换">
    <input class="theme-in" type="radio" name="theme" id="theme-auto" checked>
    <label for="theme-auto">跟随系统</label>
    <input class="theme-in" type="radio" name="theme" id="theme-light">
    <label for="theme-light">浅色</label>
    <input class="theme-in" type="radio" name="theme" id="theme-dark">
    <label for="theme-dark">深色</label>
  </div>
</div>

{{> digest}}

<main id="main" class="wrap">
{{> risk-donut}}
{{> dimensions}}
{{> apply-result-donut}}
{{> heatmap}}
{{> errors}}
{{> repo-table}}
{{> cleanup-plan}}
{{> apply-result}}
{{> log-viewer}}
{{> skipped}}
</main>

{{> footer}}
</body>
</html>
