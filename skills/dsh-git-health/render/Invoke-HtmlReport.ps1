#Requires -Version 5.1
<#
.SYNOPSIS
    PS ↔ Python 渲染桥（任务书第 5 节）。**整个 skill 里唯一允许启动外部解释器的位置**。

.DESCRIPTION
    职责：探测解释器 → 取模板指纹 → 给 report.json 写一份"乐观"的 htmlReport 状态
    → 以受控子进程调用 render_report.py → 按真实结果返回状态对象。

    五条硬约束（任务书 5.1）：
      C1 排除 WindowsApps 存根，且实跑校验（在 find_python.ps1 里）
      C2 只传绝对路径，一律 `--key=value` 单 token，不经 shell 拼串
      C3 退出码立即捕获（用 Process.ExitCode；不用 Start-Process —— 它不设置 $LASTEXITCODE）
      C4 跨进程不走 stdout 传数据，环境注入 PYTHONUTF8/PYTHONIOENCODING
      C5 渲染失败只记状态，**不改变审计/清理退出码**；仅 -RequireHtml 才 throw
      C7 子进程默认 60s 超时，超时 Kill 并记 reason=render-timeout

    返回：PSCustomObject
      @{ Status='ok'|'skipped'|'failed'; Reason; ReasonDetail; Interpreter; Version;
         Engine; DurationMs; Fingerprint; Path }
#>

. (Join-Path $PSScriptRoot 'find_python.ps1')

$Script:HtmlReportEngine = 'builtin-mustache'
$Script:HtmlReportSha = $null

function Get-GitHealthTemplateFingerprint {
    param([Parameter(Mandatory)][string]$TemplatesDir)
    if (-not $script:HtmlReportSha) {
        $script:HtmlReportSha = [System.Security.Cryptography.SHA256]::Create()
    }
    $sb = New-Object System.Text.StringBuilder
    $files = @(Get-ChildItem -LiteralPath $TemplatesDir -Recurse -File -ErrorAction Stop |
               Sort-Object -Property FullName)
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($TemplatesDir.Length).TrimStart('\', '/').Replace('\', '/')
        [void]$sb.Append($rel)
        [void]$sb.Append([char]0)
        [void]$sb.Append([System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8))
        [void]$sb.Append([char]0)
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
    $hash = $script:HtmlReportSha.ComputeHash($bytes)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant().Substring(0, 12)
}

function Write-HtmlReportStatusToJson {
    # 渲染器只读 --report-dir 内的文件，因此"本次 HTML 状态"必须落在 report.json 里
    # （任务书 7.2：HTML 状态横幅的数据源是 meta.htmlReport）。
    param(
        [Parameter(Mandatory)][string]$ReportJson,
        [Parameter(Mandatory)][hashtable]$Block
    )
    try {
        if (-not (Test-Path -LiteralPath $ReportJson)) { return $false }
        $doc = [System.IO.File]::ReadAllText($ReportJson, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -eq $doc.meta) { return $false }
        $obj = [pscustomobject]@{}
        foreach ($k in $Block.Keys) { $obj | Add-Member -NotePropertyName ([string]$k) -NotePropertyValue $Block[$k] -Force }
        $doc.meta | Add-Member -NotePropertyName 'htmlReport' -NotePropertyValue $obj -Force
        $json = ConvertTo-Json -InputObject $doc -Depth 20
        [System.IO.File]::WriteAllText($ReportJson, $json, (New-Object System.Text.UTF8Encoding($false)))
        return $true
    } catch { return $false }
}

function New-HtmlReportResult {
    param($Status, $Reason, $ReasonDetail, $Interpreter, $Version, $DurationMs, $Fingerprint, $Path)
    return [pscustomobject]@{
        Status       = [string]$Status
        Reason       = $Reason
        ReasonDetail = $ReasonDetail
        Interpreter  = $Interpreter
        Version      = $Version
        Engine       = $Script:HtmlReportEngine
        DurationMs   = $DurationMs
        Fingerprint  = $Fingerprint
        Path         = $Path
    }
}

function Write-RenderLog {
    # 渲染桥可以独立被 dot-source（验收脚本），因此写日志必须容错。
    param([string]$Message, [string]$Level = 'Warn')
    $cmd = Get-Command Write-Log -ErrorAction SilentlyContinue
    if ($cmd) { & $cmd -Message $Message -Level $Level -Scope 'render' }
}

<#
.SYNOPSIS
    生成人面报告（best-effort）。返回状态对象，不抛异常（除非 -RequireHtml）。
#>
function Invoke-HtmlReport {
    param(
        [Parameter(Mandatory)][string]$ReportDir,
        [switch]$RequireHtml,
        [string]$Python,
        [switch]$LogVerbose,
        [int]$TimeoutSec = 60
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $reportDirAbs = $null
    try { $reportDirAbs = [System.IO.Path]::GetFullPath($ReportDir) } catch { $reportDirAbs = $ReportDir }
    $reportJson = Join-Path $reportDirAbs 'report.json'
    $outPath = Join-Path $reportDirAbs 'report.html'
    $scriptPath = Join-Path $PSScriptRoot 'render_report.py'
    $templatesDir = Join-Path $PSScriptRoot 'templates'

    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        $r = New-HtmlReportResult -Status 'skipped' -Reason 'script-missing' -ReasonDetail "缺少渲染器：$scriptPath"
        Write-RenderLog "[render] 渲染器缺失：$scriptPath"
        return $r
    }
    if (-not (Test-Path -LiteralPath (Join-Path $templatesDir 'report.tpl') -PathType Leaf)) {
        $r = New-HtmlReportResult -Status 'skipped' -Reason 'template-missing' -ReasonDetail "缺少模板：$templatesDir\report.tpl"
        Write-RenderLog "[render] 模板缺失：$templatesDir"
        return $r
    }

    # ---- 解释器探测（实跑校验 + 会话缓存）----
    $probe = Find-GitHealthPython -Explicit $Python
    if ($probe.Status -ne 'ok') {
        $detail = "解释器不可用（$($probe.Reason)）"
        $r = New-HtmlReportResult -Status 'skipped' -Reason $probe.Reason -ReasonDetail $detail -Interpreter $probe.Name -Version $probe.Version
        Write-RenderLog "[render] $detail；人面报告未生成，机器面不受影响"
        # 供 HTML 状态横幅使用（跳过分支也要落状态）
        $null = Write-HtmlReportStatusToJson -ReportJson $reportJson -Block @{
            status = 'skipped'; reason = [string]$probe.Reason; reasonDetail = $detail
            interpreter = $probe.Name; interpreterVersion = $probe.Version; engine = $null
            durationMs = $null; templateFingerprint = $null; artefact = 'report.html'
        }
        return $r
    }

    $fingerprint = $null
    try { $fingerprint = Get-GitHealthTemplateFingerprint -TemplatesDir $templatesDir } catch { $fingerprint = $null }

    # ---- 渲染前的"乐观"状态：让 HTML 状态横幅在页面里如实显示解释器/引擎/指纹 ----
    # 最终耗时与真实状态由适配器回填 report.json（HTML 已在页面里，无法再改）。
    $null = Write-HtmlReportStatusToJson -ReportJson $reportJson -Block @{
        status = 'ok'; reason = $null; reasonDetail = $null
        interpreter = $probe.Name; interpreterVersion = $probe.Version; engine = $Script:HtmlReportEngine
        durationMs = $null; templateFingerprint = $fingerprint; artefact = 'report.html'
    }

    # ---- 调用渲染器：绝对路径 + --key=value 单 token（C2），受控超时（C7）----
    $arguments = @(
        $scriptPath,
        ('--report-dir=' + $reportDirAbs),
        ('--out=' + $outPath),
        ('--templates-dir=' + $templatesDir),
        '--max-log-lines=2000'
    )
    $proc = Invoke-PythonProbeProcess -Exe $probe.Path -Arguments $arguments -TimeoutSec $TimeoutSec
    $sw.Stop()
    $ms = [int]$sw.ElapsedMilliseconds

    if ($proc.TimedOut) {
        $detail = "渲染子进程超过 ${TimeoutSec}s 未结束，已 Kill"
        Write-RenderLog "[render] 超时：$detail"
        $null = Write-HtmlReportStatusToJson -ReportJson $reportJson -Block @{
            status = 'failed'; reason = 'render-timeout'; reasonDetail = $detail
            interpreter = $probe.Name; interpreterVersion = $probe.Version; engine = $Script:HtmlReportEngine
            durationMs = $ms; templateFingerprint = $fingerprint; artefact = 'report.html'
        }
        $r = New-HtmlReportResult -Status 'failed' -Reason 'render-timeout' -ReasonDetail $detail -Interpreter $probe.Name -Version $probe.Version -DurationMs $ms -Fingerprint $fingerprint
        if ($RequireHtml) { throw "HTML 渲染失败（render-timeout）：$detail" }
        return $r
    }

    if ($proc.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $outPath)) {
        $detail = ("渲染器退出码 {0}：{1}" -f $proc.ExitCode, ($proc.StdErr -replace "`r?`n", ' | ')).Trim()
        if ([string]::IsNullOrEmpty($proc.StdErr)) { $detail = "渲染器退出码 $($proc.ExitCode)，未产出 report.html" }
        Write-RenderLog "[render] 失败：$detail"
        $null = Write-HtmlReportStatusToJson -ReportJson $reportJson -Block @{
            status = 'failed'; reason = 'render-error'; reasonDetail = $detail
            interpreter = $probe.Name; interpreterVersion = $probe.Version; engine = $Script:HtmlReportEngine
            durationMs = $ms; templateFingerprint = $fingerprint; artefact = 'report.html'
        }
        $r = New-HtmlReportResult -Status 'failed' -Reason 'render-error' -ReasonDetail $detail -Interpreter $probe.Name -Version $probe.Version -DurationMs $ms -Fingerprint $fingerprint
        if ($RequireHtml) { throw "HTML 渲染失败（render-error）：$detail" }
        return $r
    }

    # 成功：回填真实耗时（HTML 已生成，页面里的 durationMs 显示为 "—"，JSON 是真值）
    $null = Write-HtmlReportStatusToJson -ReportJson $reportJson -Block @{
        status = 'ok'; reason = $null; reasonDetail = $null
        interpreter = $probe.Name; interpreterVersion = $probe.Version; engine = $Script:HtmlReportEngine
        durationMs = $ms; templateFingerprint = $fingerprint; artefact = 'report.html'
    }
    if ($LogVerbose) {
        Write-RenderLog ("[render] ok interpreter={0} {1} engine={2} {3}ms fingerprint={4}" -f $probe.Name, $probe.Version, $Script:HtmlReportEngine, $ms, $fingerprint) 'Debug'
    }
    return (New-HtmlReportResult -Status 'ok' -Reason $null -ReasonDetail $null -Interpreter $probe.Name -Version $probe.Version -DurationMs $ms -Fingerprint $fingerprint -Path $outPath)
}
