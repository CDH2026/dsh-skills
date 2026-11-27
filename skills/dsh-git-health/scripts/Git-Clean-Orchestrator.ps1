#Requires -Version 5.1
<#
.SYNOPSIS
    Git 健康诊断 · 清理编排器内核（Saga 事务层 + 组件调度）。
    与诊断内核 Git-Repo-Health-Diagnostic.ps1 **完全进程隔离、代码隔离**。

.DESCRIPTION
    设计规范（全部来自任务书 v2 第 6 节，方法名 + 出处）：

      * 微内核 / 插件架构：本文件只负责注册、契约校验、生命周期、事务；
        一切具体清理逻辑外置到 cleanups/CleanUp.<Task>.ps1。
        出处：Buschmann 等《Pattern-Oriented Software Architecture Vol.2》"Microkernel"。
      * 编排（orchestration）而非编舞：集中式控制器自带事务管理与错误处理。
        出处：ByteByteGo, Orchestration vs. Choreography in Microservices。
      * 任务注册表 + 按顺序执行：语义照抄 `git maintenance run --task=<t>`。
        出处：https://git-scm.com/docs/git-maintenance/
      * Saga 事务：事务边界 = 单仓库；Ti 配补偿 Ci；失败按 Cj..C1 逆序补偿；
        外层不提供完全原子性（正是本场景想要的仓库间隔离）。
        出处：Garcia-Molina & Salem, Sagas, ACM 1987（Princeton TR-070-87）。
      * Test/Set 幂等契约：Test 只读返回布尔，仅 false 才 Set。
        出处：Microsoft Learn, 编写自定义 DSC 资源（Get/Test/Set）。
      * plan / apply + drift refresh：apply 前重跑 Test 做漂移检测。
        出处：HashiCorp, Detecting and Managing Drift with Terraform。
      * Command 模式 + undo：每个动作携带 before 快照与反向操作。
        出处：GoF《Design Patterns》1994。
      * 一次性管理进程：不常驻、不共享状态。
        出处：The Twelve-Factor App 第六条/第十一条。

    红线（违反即验收失败）：
      1. 只动本地：禁止 push / --force / remote remove / 任何远程写。
      2. 禁止裸删：一切删除先入隔离区 + manifest.json。
      3. 被扫描/被清理根内的 logs/、quarantine/、report/ 加入排除前缀。
      4. 不修改工作区 tracked/untracked 文件内容；只动 .git 内部与本地引用。

.PARAMETER PlanFile
    已有计划文件；给出则跳过 planner，直接按计划执行（配合 -Apply）。

.PARAMETER ResultsFile
    诊断产物 report.json（或 results.json）。planner 的唯一输入源。

.PARAMETER Tier
    允许执行的最高级别：T1（默认，只做完全可逆）/ T1T2（含需快照兜底）/ All（含 T3）。

.PARAMETER Task
    只执行指定 TaskId，可重复，**按给定顺序执行**（语义同 git maintenance --task）。

.PARAMETER ExcludeTask
    排除指定 TaskId。

.PARAMETER Apply
    显式开启执行。默认关闭 = 只生成计划（plan 阶段零写操作）。

.PARAMETER ConfirmTier3
    与 -HumanPassphrase "I_UNDERSTAND" 同时给出，才允许 T3 动作。

.PARAMETER Rollback
    按 runId 回滚已执行的计划。

.EXAMPLE
    # 只出计划（默认，零写操作）
    .\Git-Clean-Orchestrator.ps1 -ResultsFile .\report.json

.EXAMPLE
    # 执行 T1 全部可逆动作
    .\Git-Clean-Orchestrator.ps1 -ResultsFile .\report.json -Apply

.NOTES
    退出码：0 全部 committed/noop；1 计划/参数/契约错；2 部分完成（有 failed/
    compensated/manual_required）；3 致命（git 缺失、journal 不可写、隔离区无法创建、熔断）。
    来源：任务书 6.8。
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [string]$PlanFile,
    [string]$ResultsFile,
    [ValidateSet('T1', 'T1T2', 'All')][string]$Tier = 'T1',
    [string[]]$Task,
    [string[]]$ExcludeTask,
    [switch]$Apply,
    [switch]$ConfirmTier3,
    [string]$HumanPassphrase,
    [string]$QuarantineDir,
    [int]$RetentionDays = 14,
    [int]$MinIndexLockAgeMin = 60,
    [int]$ActionTimeoutSec = 120,
    [string]$OutDir,
    [string]$LogDir,
    [string]$LogFile,
    [switch]$NoLogFile,
    [switch]$LogVerbose,
    [switch]$Quiet,
    [ValidateSet('Off', 'Error', 'Warn', 'Info', 'Debug')][string]$LogLevel = 'Info',
    [int]$MaxLogMB = 20,
    [int]$KeepLogs = 20,
    [switch]$NoLog,
    # ---- 人面渲染（与诊断侧同一渲染桥）----
    [switch]$NoHtml,
    [switch]$RequireHtml,
    [string]$Python,
    [switch]$Rollback,
    [string]$RunId,
    [string[]]$ActionId,
    [int]$CircuitBreakerThreshold = 5
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Script:Version = '2.0.0'
$Script:SchemaVersion = '1.0'

# 退出码常量（任务书 6.8，写死，agent 依赖它）
$Script:ExitOk = 0
$Script:ExitInvalid = 1
$Script:ExitPartial = 2
$Script:ExitFatal = 3

# ===========================================================================
# 0b. 组件共用的只读 Git 查询工具
# ---------------------------------------------------------------------------
# 这些函数被多个组件使用（如 Get-DefaultBranchName 被 RemoveMergedBranches 与
# ReattachDetachedHead 共用）。它们**必须**放在编排器里而不是某个组件里：
# 组件之间不得互相依赖私有函数 —— 否则注册顺序一变、或只启用其中一个，
# 另一个就会报"无法识别为 cmdlet"。
# 全部为只读查询，不修改仓库。
# ===========================================================================

# 取默认分支：优先 symbolic-ref refs/remotes/origin/HEAD，退化为本地 main/master。
function Get-DefaultBranchName {
    param([Parameter(Mandatory)][string]$RepoPath)
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('symbolic-ref', '--short', '-q', 'refs/remotes/origin/HEAD') -TimeoutSec 15
    if ($r.Ok) {
        $v = ([string]$r.StdOut).Trim()
        if ($v -match '^origin/(.+)$') { return $Matches[1] }
        if ($v -ne '') { return $v }
    }
    foreach ($cand in @('main', 'master')) {
        $probe = Invoke-Git -RepoPath $RepoPath -Arguments @('show-ref', '--verify', '--quiet', "refs/heads/$cand") -TimeoutSec 10
        if ($probe.Ok -and $probe.ExitCode -eq 0) { return $cand }
    }
    return $null
}

# 仓库是否处于游离 HEAD 状态（只读）。
function Test-DetachedHead {
    param([Parameter(Mandatory)][string]$RepoPath)
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('symbolic-ref', '--short', '-q', 'HEAD') -TimeoutSec 15
    if (-not $r.Ok) { return $true }
    return ([string]$r.StdOut).Trim() -eq ''
}

# 工作区是否干净（只读）。有未提交改动时返回 false。
function Test-CleanWorktree {
    param([Parameter(Mandatory)][string]$RepoPath)
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('status', '--porcelain') -TimeoutSec 20
    if (-not $r.Ok) { return $false }
    return ([string]$r.StdOut).Trim() -eq ''
}

# 把"空数组 / $null / 元素本身还是数组"的返回值扁平化成真正的元素列表。
# 存在的理由：PowerShell 中 `return @()` 经管道会变成 1 个 $null，于是
# `@(Get-X).Count -eq 0` 恒为假 —— 这类假阳性会让 planner 为不该动手的仓库
# 生成动作，执行时必然失败。所有组件都必须用它消费数组型查询结果。
function Get-Flattened {
    param([object]$InputObject)
    $out = @()
    foreach ($raw in @($InputObject)) {
        if ($null -eq $raw) { continue }
        if ($raw -is [array]) {
            foreach ($inner in $raw) { if ($null -ne $inner) { $out += $inner } }
        } else {
            $out += $raw
        }
    }
    return $out
}

# 安全取键：同时兼容 [ordered]/Hashtable 与 ConvertFrom-Json 得到的 PSCustomObject。
# 直接对 PSCustomObject 用 $obj['key'] 会抛
# "无法处理 System.Management.Automation.PSObject 的属性"。
# 所有读取 Action / Result / Plan 节点的代码都必须经此函数。
function Get-PropValue {
    param(
        [object]$Object,
        [Parameter(Mandatory)][string]$Name,
        [object]$Default = $null
    )
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

# 把任意对象（PSCustomObject / 字典 / $null）转换成 [ordered] 字典，
# 供需要 .Keys / [$k] 访问的代码使用。
# 存在理由：plan 文件反序列化后的 before/after 是 PSCustomObject，
# 组件里对这些值做 .Keys 枚举会抛"无法处理 PSObject 的属性"。
function ConvertTo-PropDictionary {
    param([object]$Object)
    $out = [ordered]@{}
    if ($null -eq $Object) { return $out }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in $Object.Keys) { $out[[string]$k] = $Object[$k] }
        return $out
    }
    foreach ($pr in $Object.PSObject.Properties) { $out[$pr.Name] = $pr.Value }
    return $out
}

# ===========================================================================
# 0. Git 调用层（唯一出口：组件禁止自己 spawn git）
# ===========================================================================

$Script:GitExe = 'git'
$Script:GitVersionText = $null
$Script:GitVersionMajor = 0
$Script:GitVersionMinor = 0
$Script:GitSupportsNoOptionalLocks = $false

# 初始化 git 能力与本进程的防污染环境变量。
function Initialize-GitCapabilities {
    $g = Get-Command git -ErrorAction SilentlyContinue
    if ($null -eq $g) { return $false }
    $Script:GitExe = $g.Source

    # 防污染 + 防挂起：写进程环境，所有子进程继承
    $env:GIT_OPTIONAL_LOCKS = '0'
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:GCM_INTERACTIVE = 'never'
    $env:GIT_ASKPASS = 'echo'
    $env:SSH_ASKPASS = 'echo'
    $env:GIT_SSH_COMMAND = 'ssh -oBatchMode=yes -oConnectTimeout=5 -oNumberOfPasswordPrompts=0'

    try {
        $out = & $Script:GitExe --version 2>$null
        $Script:GitVersionText = [string]($out | Select-Object -First 1)
        if ($Script:GitVersionText -match '(\d+)\.(\d+)') {
            $Script:GitVersionMajor = [int]$Matches[1]
            $Script:GitVersionMinor = [int]$Matches[2]
            $Script:GitSupportsNoOptionalLocks = ($Script:GitVersionMajor -gt 2) -or
                ($Script:GitVersionMajor -eq 2 -and $Script:GitVersionMinor -ge 15)
        }
    } catch { }
    return $true
}

# 杀整棵进程树（清理侧同样需要，避免 git 卡死拖住整批）
function Stop-ProcessTree {
    param([System.Diagnostics.Process]$Process)
    if ($null -eq $Process) { return }
    try {
        if ($Process.HasExited) { return }
        $pid = $Process.Id
        & taskkill.exe /PID $pid /T /F 2>$null | Out-Null
        Start-Sleep -Milliseconds 100
        try { if (-not $Process.HasExited) { $Process.Kill() } } catch { }
    } catch { }
}

# 统一的 git 执行入口。所有清理组件的命令都必须走这里，从而自动继承：
#   -c core.quotePath=false / --no-optional-locks / 凭据静默 / stdin 切断 /
#   超时杀进程树 / 双流异步排空（防管道死锁）。
function Invoke-Git {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutSec = 30
    )
    $inject = @('-c', 'core.quotePath=false')
    if ($Script:GitSupportsNoOptionalLocks) { $inject += '--no-optional-locks' }
    $fullArgs = $inject + $Arguments

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Script:GitExe
    $psi.WorkingDirectory = $RepoPath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true

    if ($PSVersionTable.PSVersion.Major -ge 7) {
        foreach ($a in $fullArgs) { [void]$psi.ArgumentList.Add($a) }
    } else {
        $psi.Arguments = ConvertTo-NativeArgString $fullArgs
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        try { [void]$proc.Start() } catch {
            return [pscustomobject]@{ Ok = $false; ExitCode = -1; StdOut = ''; StdErr = $_.Exception.Message; TimedOut = $false }
        }
        try { $proc.StandardInput.Close() } catch { }
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        $timedOut = $false
        if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
            $timedOut = $true
            Stop-ProcessTree -Process $proc
        }
        $stdout = ''; $stderr = ''
        try { if ($outTask) { $stdout = $outTask.Result } } catch { }
        try { if ($errTask) { $stderr = $errTask.Result } } catch { }
        $code = -1
        if ($proc.HasExited) { try { $code = $proc.ExitCode } catch { } }
        try { $proc.Dispose() } catch { }
        return [pscustomobject]@{
            Ok = ($code -eq 0 -and -not $timedOut); ExitCode = $code
            StdOut = $stdout; StdErr = $stderr; TimedOut = $timedOut
        }
    } catch {
        try { if (-not $proc.HasExited) { Stop-ProcessTree -Process $proc } } catch { }
        return [pscustomobject]@{ Ok = $false; ExitCode = -1; StdOut = ''; StdErr = $_.Exception.Message; TimedOut = $false }
    }
}

# PS 7 用 ArgumentList；PS 5.1 只能拼字符串，需要正确加引号。
function ConvertTo-NativeArgString {
    param([string[]]$Arguments)
    $parts = @()
    foreach ($a in $Arguments) {
        $s = [string]$a
        if ($s -eq '') { $parts += '""'; continue }
        if ($s -match '[\s"]') { $parts += '"' + ($s -replace '"', '\"') + '"' }
        else { $parts += $s }
    }
    return ($parts -join ' ')
}

# ===========================================================================
# 1. 日志（与诊断侧同格式，kind=apply / plan，前缀 apply- / plan-）
# ===========================================================================

$Script:LogLevelRank = @{ 'Debug' = 10; 'Info' = 20; 'Warn' = 30; 'Error' = 40; 'Fatal' = 50; 'Off' = 99 }
$Script:LogState = $null

# ---- runtime 落点：与 Git-Repo-Health-Diagnostic.ps1 的 Resolve-GitHealthRuntime 同形 ----
# （两侧进程各自解析，不互相 dot-source：清理端不得依赖诊断内核的任何实现细节。）
function Resolve-GitHealthRuntime {
    $candidates = New-Object System.Collections.Generic.List[object]
    # runtime 根必须正好是 skill 根：
    #   打包布局：$PSScriptRoot = <skill>\scripts   → skill 根 = 父级
    #   开发布局：$PSScriptRoot = <开发根>           → skill 根 = 自身（开发根就是包根）
    # 只上跳"一级且在 scripts/ 下时才跳"，既不漏跳也不多跳。
    $skillRoot = $null
    try {
        if ((Split-Path -Leaf $PSScriptRoot) -eq 'scripts') {
            $skillRoot = Split-Path -Parent $PSScriptRoot
        } else {
            $skillRoot = $PSScriptRoot
        }
    } catch { $skillRoot = $null }
    if (-not [string]::IsNullOrEmpty($skillRoot)) {
        $candidates.Add([pscustomobject]@{ Dir = (Join-Path $skillRoot 'runtime'); Degraded = $false })
    }
    if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
        $candidates.Add([pscustomobject]@{ Dir = (Join-Path (Join-Path $env:LOCALAPPDATA 'GitHealth') 'runtime'); Degraded = $true })
    }
    $lastReason = '无法解析任何 runtime 候选目录'
    foreach ($c in $candidates) {
        try {
            foreach ($name in @('logs', 'reports', 'quarantine', 'cache')) {
                $dir = Join-Path $c.Dir $name
                if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop }
            }
            $probe = Join-Path $c.Dir ('.write-probe-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            $root = [System.IO.Path]::GetFullPath($c.Dir)
            return [pscustomobject]@{
                Root = $root; Logs = (Join-Path $root 'logs'); Reports = (Join-Path $root 'reports')
                Quarantine = (Join-Path $root 'quarantine'); Cache = (Join-Path $root 'cache')
                Degraded = [bool]$c.Degraded; Reason = $(if ($c.Degraded) { $lastReason } else { $null })
            }
        } catch { $lastReason = "runtime 候选不可写：$($_.Exception.Message)" }
    }
    return [pscustomobject]@{ Root = $null; Logs = $null; Reports = $null; Quarantine = $null; Cache = $null; Degraded = $true; Reason = $lastReason }
}

# 控制台唯一出口：Count / Banner / Error（与诊断侧同一张表）
$Script:ConsoleQuiet = $false
function Write-Console {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [ValidateSet('Count','Banner','Error')][string]$Kind = 'Count',
        [string]$Color
    )
    if ($Kind -eq 'Banner' -and $Script:ConsoleQuiet) { return }
    if ([string]::IsNullOrEmpty($Text)) { Write-Host ''; return }
    if ([string]::IsNullOrEmpty($Color)) { Write-Host $Text } else { Write-Host $Text -ForegroundColor $Color }
}

function Copy-RunLogToReportDir {
    param([Parameter(Mandatory)][string]$ReportDir)
    if ($null -eq $Script:LogState -or -not $Script:LogState.Enabled) { return $null }
    try {
        $src = [string]$Script:LogState.Path
        if ([string]::IsNullOrEmpty($src) -or -not (Test-Path -LiteralPath $src)) { return $null }
        # 用 runId 而不是时间戳：同一 run 的第二次复制覆盖第一次，避免报告目录里
        # 出现两份几乎相同的日志，让人面日志面板出现重复行。
        $dst = Join-Path $ReportDir ("{0}-{1}.log" -f $Script:LogState.Kind, $Script:LogState.RunId)
        [System.IO.File]::Copy($src, $dst, $true)
        return $dst
    } catch { return $null }
}

# 人面渲染桥：cleanup 链路与审计链路共用同一份 render/（DB-4：HTML 覆盖两条链路）
# 渲染桥路径：兼容两种布局
#   开发布局：<root>/Git-Repo-Health-Diagnostic.ps1 + <root>/render/
#   打包布局：<skill>/scripts/Git-Repo-Health-Diagnostic.ps1 + <skill>/render/
$script:RenderBridgePath = $null
foreach ($cand in @(
    (Join-Path (Join-Path $PSScriptRoot 'render') 'Invoke-HtmlReport.ps1'),
    (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'render') 'Invoke-HtmlReport.ps1')
)) {
    if (Test-Path -LiteralPath $cand -PathType Leaf) { $script:RenderBridgePath = $cand; break }
}
if ($null -eq $script:RenderBridgePath) {
    $script:RenderBridgePath = Join-Path (Join-Path $PSScriptRoot 'render') 'Invoke-HtmlReport.ps1'
}
if (Test-Path -LiteralPath $script:RenderBridgePath -PathType Leaf) {
    . $script:RenderBridgePath
}

function Resolve-LogDirectory {
    param([string]$RequestedDir)
    if (-not [string]::IsNullOrEmpty($RequestedDir)) {
        $abs = $null
        try { $abs = [System.IO.Path]::GetFullPath($RequestedDir) } catch { $abs = $RequestedDir }
        try {
            if (-not (Test-Path -LiteralPath $abs)) { $null = New-Item -ItemType Directory -Path $abs -Force -ErrorAction Stop }
            $probe = Join-Path $abs ('.write-probe-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Dir = $abs; Degraded = $false; Reason = $null; Failed = $false }
        } catch {
            return [pscustomobject]@{ Dir = $abs; Degraded = $false; Reason = "显式 -LogDir 不可写：$($_.Exception.Message)"; Failed = $true }
        }
    }
    $pkgDir = $null
    try { $pkgDir = Join-Path $PSScriptRoot 'logs' } catch { $pkgDir = $null }
    $reason = '无法解析 runtime 目录'
    $rt = $Script:Runtime
    if ($null -eq $rt) { $rt = Resolve-GitHealthRuntime; $Script:Runtime = $rt }
    if ($null -ne $rt -and -not [string]::IsNullOrEmpty($rt.Logs)) {
        try {
            $probe = Join-Path $rt.Logs ('.write-probe-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Dir = [System.IO.Path]::GetFullPath($rt.Logs); Degraded = [bool]$rt.Degraded; Reason = $rt.Reason; Failed = $false }
        } catch {
            $reason = "runtime/logs 不可写：$($_.Exception.Message)"
        }
    }
    $tempDir = Join-Path (Join-Path $env:TEMP 'GitHealth') 'logs'
    try {
        if (-not (Test-Path -LiteralPath $tempDir)) { $null = New-Item -ItemType Directory -Path $tempDir -Force -ErrorAction Stop }
        return [pscustomobject]@{ Dir = [System.IO.Path]::GetFullPath($tempDir); Degraded = $true; Reason = $reason; Failed = $false }
    } catch {
        return [pscustomobject]@{ Dir = $null; Degraded = $true; Reason = "$reason；TEMP 亦不可写"; Failed = $true }
    }
}

function Initialize-Logging {
    param(
        [ValidateSet('audit','apply','plan')][string]$Kind = 'apply',
        [string]$LogDir,
        [string]$LogFile,
        [switch]$NoLogFile,
        [switch]$LogVerbose,
        [ValidateSet('Off','Error','Warn','Info','Debug')][string]$LogLevel = 'Info',
        [int]$MaxLogMB = 20,
        [int]$KeepLogs = 20,
        [switch]$NoLog
    )
    $verboseFile = ([bool]$LogVerbose -or $LogLevel -eq 'Debug')
    $fileRank = [int]$Script:LogLevelRank[$LogLevel]
    if ($verboseFile -and $fileRank -gt 10) { $fileRank = 10 }
    $Script:LogState = [pscustomobject]@{
        Enabled = $false; Dir = $null; Path = $null; ErrorPath = $null; Kind = $Kind
        Level = $LogLevel; LevelRank = $fileRank; LogVerbose = $verboseFile
        MaxBytes = [long]$MaxLogMB * 1MB; KeepLogs = $KeepLogs
        Degraded = $false; Written = 0; RunId = (Get-Date).ToString('yyyyMMdd-HHmmss')
        FatalCount = 0; ErrorCount = 0; WarnCount = 0; InfoCount = 0; DebugCount = 0
        Disabled = $false
        Mutex = New-Object System.Object
    }
    if ($NoLog -or $NoLogFile -or $LogLevel -eq 'Off') { $Script:LogState.Disabled = $true; return $Script:LogState }

    if (-not [string]::IsNullOrEmpty($LogFile)) {
        $absFile = $null
        try { $absFile = [System.IO.Path]::GetFullPath($LogFile) } catch { $absFile = $LogFile }
        $res = Resolve-LogDirectory -RequestedDir (Split-Path -Parent $absFile)
        if ($null -eq $res.Dir -or [bool]$res.Failed) {
            Write-Warning "[G1] -LogFile 不可写：$($res.Reason)"
            $Script:LogState.Disabled = $true
            return $Script:LogState
        }
        $Script:LogState.Dir = $res.Dir
        $Script:LogState.Path = $absFile
    } else {
        $res = Resolve-LogDirectory -RequestedDir $LogDir
        if ($null -eq $res.Dir) {
            Write-Warning "[G1] 日志无法落盘，仅输出到控制台：$($res.Reason)"
            $Script:LogState.Disabled = $true
            return $Script:LogState
        }
        $stamp = $Script:LogState.RunId
        $Script:LogState.Dir = $res.Dir
        $Script:LogState.Path = Join-Path $res.Dir ("$Kind-$stamp-p$PID.log")
    }
    $Script:LogState.ErrorPath = Join-Path $Script:LogState.Dir 'error-latest.log'
    $Script:LogState.Enabled = $true
    $Script:LogState.Degraded = [bool]$res.Degraded
    if ($res.Degraded) {
        Write-Warning "[G1] 包内 logs/ 不可写，已降级到 $($res.Dir)（原因：$($res.Reason)）"
        Write-Log -Message "日志降级：$($res.Reason)；实际目录 $($res.Dir)" -Level 'Warn' -Scope 'cleanup'
    }
    try {
        $old = @(Get-ChildItem -LiteralPath $res.Dir -Filter "$Kind-*.log" -File -ErrorAction SilentlyContinue |
                 Sort-Object -Property LastWriteTimeUtc -Descending)
        if ($old.Count -ge $KeepLogs) {
            foreach ($f in ($old | Select-Object -Skip ([Math]::Max(0, $KeepLogs - 1)))) {
                try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue } catch { }
            }
        }
    } catch { }
    return $Script:LogState
}

function Write-LogFileLine {
    param([string]$Path, [string]$Line)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Line + "`r`n")
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush() } finally { $fs.Dispose() }
            return $true
        } catch { if ($attempt -lt 2) { Start-Sleep -Milliseconds (50 * [Math]::Pow(4, $attempt)) } }
    }
    return $false
}

function Invoke-LogRotation {
    param([string]$Path, [long]$MaxBytes)
    if ($MaxBytes -le 0) { return }
    try {
        $fi = [System.IO.FileInfo]::new($Path)
        if (-not $fi.Exists -or $fi.Length -lt $MaxBytes) { return }
        for ($i = 3; $i -ge 1; $i--) {
            $src = if ($i -eq 1) { $Path } else { "$Path.$($i - 1)" }
            $dst = "$Path.$i"
            if (Test-Path -LiteralPath $src) {
                if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue }
                Move-Item -LiteralPath $src -Destination $dst -Force -ErrorAction SilentlyContinue
            }
        }
    } catch { }
}

# 密钥脱敏：清理侧同样禁止把凭据明文写进日志/报告（任务书 6.4 红线 3）
function Protect-SecretValue {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    if ($Value.Length -le 10) { return '******' }
    return $Value.Substring(0, 4) + '***' + $Value.Substring($Value.Length - 4)
}

function Protect-UrlCredential {
    param([string]$Url)
    if ([string]::IsNullOrEmpty($Url)) { return $Url }
    return [regex]::Replace($Url, '(://[^/@\s]+)@', '://***@')
}

function ConvertTo-MaskedText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    # 高置信度密钥形态（足够覆盖日志误打印的场景）；URL 内联凭据单独处理
    $patterns = @(
        'gh[pousr]_[A-Za-z0-9]{36}',
        'github_pat_\w{22,}',
        'glpat-[A-Za-z0-9\-_]{20}',
        'AKIA[0-9A-Z]{16}',
        'AIza[0-9A-Za-z\-_]{35}',
        'sk_(?:live|test)_[0-9a-zA-Z]{24,}',
        'xox[baprs]-[0-9A-Za-z\-]{10,72}',
        'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}',
        '(?i)-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----[\s\S]{64,}?KEY(?: BLOCK)?-----'
    )
    $result = $Text
    foreach ($p in $patterns) {
        try {
            $result = [regex]::Replace($result, $p, {
                param($m)
                $v = $m.Value
                if ($v.Length -le 10) { return '******' }
                return $v.Substring(0, 4) + '***' + $v.Substring($v.Length - 4)
            })
        } catch { }
    }
    return $result
}

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Fatal','Error','Warn','Info','Debug')][string]$Level = 'Info',
        [string]$Scope = 'cleanup'
    )
    $state = $Script:LogState
    $rank = 20
    if ($Script:LogLevelRank.ContainsKey($Level)) { $rank = [int]$Script:LogLevelRank[$Level] }

    $safe = $Message
    try { $safe = Protect-UrlCredential -Url $safe } catch { }
    try { $safe = ConvertTo-MaskedText -Text $safe } catch { }

    if ($null -ne $state) {
        switch ($Level) {
            'Fatal' { $state.FatalCount = [int]$state.FatalCount + 1; $state.ErrorCount = [int]$state.ErrorCount + 1 }
            'Error' { $state.ErrorCount = [int]$state.ErrorCount + 1 }
            'Warn'  { $state.WarnCount = [int]$state.WarnCount + 1 }
            'Info'  { $state.InfoCount = [int]$state.InfoCount + 1 }
            'Debug' { $state.DebugCount = [int]$state.DebugCount + 1 }
        }
    }

    switch ($Level) {
        'Fatal' { try { $Host.UI.WriteErrorLine("[FATAL] $safe") } catch { Write-Host "[FATAL] $safe" } }
        'Error' { try { $Host.UI.WriteErrorLine("[ERROR] $safe") } catch { Write-Host "[ERROR] $safe" } }
        'Debug' { Write-Verbose "[Debug][$Scope] $safe" }
        default { }
    }

    if ($null -eq $state -or -not $state.Enabled) { return }
    if ($Level -eq 'Debug' -and -not $state.LogVerbose) { return }
    if ($rank -lt $state.LevelRank) { return }

    $iso = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
    $line = "$iso [$Level] [$Scope] $safe"
    [System.Threading.Monitor]::Enter($state.Mutex)
    try {
        Invoke-LogRotation -Path $state.Path -MaxBytes $state.MaxBytes
        if (Write-LogFileLine -Path $state.Path -Line $line) { $state.Written = [int]$state.Written + 1 }
        if ($Level -eq 'Fatal' -or $Level -eq 'Error') { [void](Write-LogFileLine -Path $state.ErrorPath -Line $line) }
    } finally { [System.Threading.Monitor]::Exit($state.Mutex) }
}

function Write-LogRunEnd {
    param([int]$ExitCode, [int]$Repos = 0, [int]$Actions = 0, [double]$ElapsedSec = 0)
    Write-Log -Message ("RUN_END exit={0} repos={1} actions={2} elapsed={3}" -f $ExitCode, $Repos, $Actions, [Math]::Round($ElapsedSec, 1)) -Level 'Info' -Scope 'export'
}

# ===========================================================================
# 1b. 组件可见的只读上下文
# ---------------------------------------------------------------------------
# 组件（CleanUp.*.ps1）不解析命令行、不读配置文件 —— 那是策略层的事
# （Unix Rule of Separation: separate policy from mechanism）。
# 需要策略参数时（如 -MinIndexLockAgeMin、-RetentionDays）从这两个变量读，
# 由编排器在调度前填充。
# ===========================================================================

# 策略参数字典：键名与组件约定一致
$Script:OrchestratorConfig = @{
    MinIndexLockAgeMin = 60
    RetentionDays      = 14
    QuarantineDir      = $null
}

# 当前 run 的隔离区绝对路径（组件 Move-ToQuarantine / 还原时使用）
$Script:CurrentQuarantineDir = $null
#Requires -Version 5.1
<#
    追加到 Git-Clean-Orchestrator.ps1 的第 2 段：
    registry 加载 / 契约校验 / capability 门禁 / planner / journal(WAL) /
    Saga 状态机 / 仓库锁 / 隔离区 + manifest / plan 与 apply-result 导出。
    本文件不含任何具体清理逻辑（Rule of Separation）。
#>

# ===========================================================================
# 2. 组件注册表与契约校验
# ===========================================================================

# 组件必须导出的 6 个符号（任务书 6.2）。缺一即注册失败（Rule of Repair：
# 失败要响，不静默跳过）。
$Script:RequiredSymbols = @(
    'Get-CleanupMeta',
    'Test-CleanupApplicability',
    'Get-CleanupSnapshot',
    'New-CleanupAction',
    'Invoke-CleanupApply',
    'Undo-CleanupApply'
)

# 读取 registry.json（唯一注册事实源，Unix Rule of Representation：
# 把知识叠入数据，让逻辑质朴）。
function Read-CleanupRegistry {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "找不到组件注册表：$Path"
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $doc = $raw | ConvertFrom-Json
    if ($null -eq $doc -or $null -eq $doc.tasks) {
        throw "registry.json 结构非法：缺少 tasks 数组"
    }
    $list = @()
    foreach ($t in @($doc.tasks)) {
        $list += [pscustomobject]@{
            id       = [string]$t.id
            file     = [string]$t.file
            order    = [int]$t.order
            tier     = [string]$t.tier
            enabled  = $(if ($null -eq $t.enabled) { $true } else { [bool]$t.enabled })
            summary  = [string]$t.summary
        }
    }
    return $list
}

# 契约校验：dot-source 组件后必须导出 6 个符号。返回 { Ok; Symbols; Error }。
function Test-CleanupContract {
    param([Parameter(Mandatory)][string]$ComponentPath)
    if (-not (Test-Path -LiteralPath $ComponentPath)) {
        return [pscustomobject]@{ Ok = $false; Error = "组件文件不存在：$ComponentPath" }
    }
    $sandbox = [powershell]::Create()
    try {
        [void]$sandbox.AddScript("`$ErrorActionPreference='Stop'")
        [void]$sandbox.AddScript(". '$ComponentPath'")
        [void]$sandbox.AddScript('$names = @(Get-ChildItem Function:\ | ForEach-Object { $_.Name }); $names -join ","')
        $out = $sandbox.Invoke()
        if ($sandbox.Streams.Error.Count -gt 0) {
            return [pscustomobject]@{ Ok = $false; Error = "组件加载报错：$($sandbox.Streams.Error[0].ToString())" }
        }
        $defined = @()
        if ($out.Count -gt 0) { $defined = @(([string]$out[$out.Count - 1]) -split ',' | Where-Object { $_ -ne '' }) }
        $missing = @()
        foreach ($sym in $Script:RequiredSymbols) {
            if ($defined -notcontains $sym) { $missing += $sym }
        }
        if ($missing.Count -gt 0) {
            return [pscustomobject]@{ Ok = $false; Error = "缺少必需符号：$($missing -join ', ')" }
        }
        return [pscustomobject]@{ Ok = $true; Error = $null }
    } finally {
        try { $sandbox.Dispose() } catch { }
    }
}

# 校验组件并读取其 meta（在独立 runspace 内执行，不污染调用方作用域）。
# 注意：本函数**不做 dot-source** —— 在函数内 dot-source 会让组件函数随函数
# 返回而消失，调用方随后调 Test-CleanupApplicability 会报"无法识别"。
# 真正的 dot-source 由 Main 在自己的作用域完成（见 Invoke-ComponentLoad）。
function Import-CleanupComponent {
    param(
        [Parameter(Mandatory)][string]$ComponentPath,
        [Parameter(Mandatory)][string]$ExpectedId
    )
    $check = Test-CleanupContract -ComponentPath $ComponentPath
    if (-not $check.Ok) {
        throw "组件契约校验失败（$ExpectedId）：$($check.Error)"
    }

    $sandbox = [powershell]::Create()
    try {
        [void]$sandbox.AddScript("`$ErrorActionPreference='Stop'")
        [void]$sandbox.AddScript(". '$ComponentPath'")
        [void]$sandbox.AddScript('Get-CleanupMeta | ConvertTo-Json -Depth 8 -Compress')
        $out = $sandbox.Invoke()
        if ($sandbox.Streams.Error.Count -gt 0) {
            throw "组件 meta 读取失败（$ExpectedId）：$($sandbox.Streams.Error[0].ToString())"
        }
        $jsonText = [string]($out | Select-Object -Last 1)
        $meta = $jsonText | ConvertFrom-Json
        if ([string]$meta.id -ne $ExpectedId) {
            throw "组件 id 与注册表不一致：registry=$ExpectedId，组件=$($meta.id)"
        }
        # 转回有序字典，保持键序稳定
        $ordered = [ordered]@{}
        foreach ($pr in $meta.PSObject.Properties) { $ordered[$pr.Name] = $pr.Value }
        return $ordered
    } finally {
        try { $sandbox.Dispose() } catch { }
    }
}

# ---------------------------------------------------------------------------
# 组件名称隔离加载
# ---------------------------------------------------------------------------
# 为什么不直接 dot-source：10 个组件每个都导出同名 6 函数
# （Get-CleanupMeta / Test-CleanupApplicability / ...）。在同一作用域依次
# dot-source，后加载的会覆盖先加载的，最终只有最后一个组件的函数可用 ——
# planner 会把其余 9 个组件全部判为"不适用"，计划恒为 0 个动作。
#
# 做法：磁盘上仍严格要求 6 个契约符号（契约校验不变）；加载时把这 6 个名字
# 机械重写为 <Id>__<Symbol> 再 dot-source，各组件互不覆盖；调度统一经
# Invoke-CleanupFn 按句柄转发。
#
# 为什么不用 New-Module 隔离：模块有独立 SessionState，组件里的
# $Script:OrchestratorConfig / Invoke-Git / Write-Log 会解析不到（它们定义在
# 本脚本作用域）。前缀重写既隔离名字，又保持共用基础设施可见。
# ---------------------------------------------------------------------------
$Script:ContractSymbols = @(
    'Get-CleanupMeta'
    'Test-CleanupApplicability'
    'Get-CleanupSnapshot'
    'New-CleanupAction'
    'Invoke-CleanupApply'
    'Undo-CleanupApply'
)

# 只做文本重写，无副作用：把 6 个契约符号改成 <Id>__<Symbol>。
# 返回重写后的脚本文本（由调用方在自己的作用域里执行）。
function Get-ComponentRewrittenSource {
    param(
        [Parameter(Mandatory)][string]$ComponentPath,
        [Parameter(Mandatory)][string]$Id
    )
    $src = [System.IO.File]::ReadAllText($ComponentPath, [System.Text.Encoding]::UTF8)
    $prefix = $Id + '__'
    foreach ($sym in $Script:ContractSymbols) {
        $pattern = '(?<![A-Za-z0-9_\-])' + [regex]::Escape($sym) + '(?![A-Za-z0-9_])'
        $src = [regex]::Replace($src, $pattern, ($prefix + $sym))
    }
    return $src
}

# 校验重写后的 6 个函数是否真的在当前作用域可见。
function Test-ComponentLoaded {
    param(
        [Parameter(Mandatory)][string]$Id
    )
    $prefix = $Id + '__'
    $missing = @()
    foreach ($sym in $Script:ContractSymbols) {
        $fnName = $prefix + $sym
        if (-not (Get-Command -Name $fnName -CommandType Function -ErrorAction SilentlyContinue)) { $missing += $sym }
    }
    return [pscustomobject]@{ Ok = ($missing.Count -eq 0); Missing = $missing }
}

# 统一调度入口：所有组件调用都必须经这里，禁止直接写组件函数名
function Invoke-CleanupFn {
    param(
        [Parameter(Mandatory)]$Component,
        [Parameter(Mandatory)][string]$Name,
        [object[]]$Arguments = @()
    )
    $fnName = $Component.Prefix + $Name
    $cmd = Get-Command -Name $fnName -CommandType Function -ErrorAction Stop
    $n = $Arguments.Count
    if ($n -eq 0) { return (& $cmd) }
    if ($n -eq 1) { return (& $cmd $Arguments[0]) }
    if ($n -eq 2) { return (& $cmd $Arguments[0] $Arguments[1]) }
    if ($n -eq 3) { return (& $cmd $Arguments[0] $Arguments[1] $Arguments[2]) }
    throw "Invoke-CleanupFn 不支持 $n 个参数（$fnName）"
}

# 注意：不存在"加载组件的辅助函数"——任何函数内 dot-source 都只在该函数作用域
# 生效，返回即失效。组件的 dot-source 必须直接写在调用方（Main）体内。

# ===========================================================================
# 3. capability 门禁
# ===========================================================================

# 判定组件声明的 requiresCapabilities 是否满足。返回 { Ok; Missing[] }。
# 不满足 → 该动作 state='skipped_capability'，不报错（任务书 6.2）。
function Test-CapabilityGate {
    param(
        [Parameter(Mandatory)]$Meta,
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][hashtable]$RepoFacts
    )
    $missing = @()
    $caps = @()
    if ($Meta.Contains('requiresCapabilities')) { $caps = @($Meta['requiresCapabilities']) }
    foreach ($cap in $caps) {
        $c = [string]$cap
        # 注意：这里刻意用 if/elseif 而不是 `switch -Regex`。switch 的脚本块会引入
        # 新的作用域，闭包外变量（$c / $missing）在部分宿主下不可见，导致
        # "无法检索变量 $c" 而不是给出判定结论 —— 门禁功能静默失效。
        if ($c -match '^git>=') {
            $req = [version]($c -replace '^git>=', '')
            $cur = [version]("$($Script:GitVersionMajor).$($Script:GitVersionMinor)")
            if ($cur -lt $req) { $missing += $c }
        }
        elseif ($c -eq 'lfs') {
            if (-not $RepoFacts['HasLfs']) { $missing += $c }
        }
        elseif ($c -eq 'not-bare') {
            if ($RepoFacts['IsBare']) { $missing += $c }
        }
        elseif ($c -eq 'not-in-rebase') {
            if ($RepoFacts['InRebase']) { $missing += $c }
        }
        elseif ($c -eq 'worktree') {
            if (-not $RepoFacts['HasWorktree']) { $missing += $c }
        }
        else {
            # 未知能力：视为不满足（保守，绝不假装支持）
            $missing += $c
        }
    }
    return [pscustomobject]@{ Ok = ($missing.Count -eq 0); Missing = $missing }
}

# 采集仓库级事实（只读）：供 capability 门禁与 planner 使用。
function Get-RepoFacts {
    param([Parameter(Mandatory)][string]$RepoPath)
    $facts = @{
        IsBare = $false; HasLfs = $false; InRebase = $false; HasWorktree = $false
        Branch = ''; HeadSha = ''
    }
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('rev-parse', '--is-bare-repository') -TimeoutSec 15
    if ($r.Ok) { $facts['IsBare'] = ([string]$r.StdOut).Trim() -eq 'true' }

    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('symbolic-ref', '--short', '-q', 'HEAD') -TimeoutSec 15
    if ($r.Ok) { $facts['Branch'] = ([string]$r.StdOut).Trim() }

    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('rev-parse', 'HEAD') -TimeoutSec 15
    if ($r.Ok) { $facts['HeadSha'] = ([string]$r.StdOut).Trim() }

    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('lfs', 'version') -TimeoutSec 15
    $facts['HasLfs'] = [bool]$r.Ok

    # rebase 进行中的标志文件
    $gd = Join-Path $RepoPath '.git'
    foreach ($marker in @('rebase-merge', 'rebase-apply')) {
        if (Test-Path -LiteralPath (Join-Path $gd $marker)) { $facts['InRebase'] = $true }
    }
    if (Test-Path -LiteralPath (Join-Path $gd 'worktrees')) { $facts['HasWorktree'] = $true }
    return $facts
}

# ===========================================================================
# 4. planner：只消费 results.json 的字段，绝不重跑 git 判断病情
# ===========================================================================

# 从诊断报告里取仓库数组。兼容 report.json（repositories）与任务书 5.2 的
# results.json（repos）。
function Read-DiagnosisResults {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "找不到诊断结果文件：$Path" }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $doc = $raw | ConvertFrom-Json
    $repos = @()
    if ($null -ne $doc.PSObject.Properties['repositories']) { $repos = @($doc.repositories) }
    elseif ($null -ne $doc.PSObject.Properties['repos']) { $repos = @($doc.repos) }
    else { throw "诊断结果结构非法：既无 repositories 也无 repos" }
    return [pscustomobject]@{
        Doc   = $doc
        Repos = $repos
        Path  = (Resolve-Path -LiteralPath $Path).Path
    }
}

# 取仓库对象里的扁平字段（兼容 fields 包装与直接字段两种形态）
function Get-RepoField {
    param($Repo, [string]$Name)
    if ($null -eq $Repo) { return $null }
    if ($null -ne $Repo.PSObject.Properties['fields']) {
        $f = $Repo.fields
        if ($null -ne $f -and $null -ne $f.PSObject.Properties[$Name]) { return $f.$Name }
    }
    if ($null -ne $Repo.PSObject.Properties[$Name]) { return $Repo.$Name }
    return $null
}

# 生成计划动作：对每个启用组件、每个仓库跑 Test-CleanupApplicability。
# 这是 plan 阶段的核心，**零写操作**（Test 必须只读）。
function New-CleanupPlan {
    param(
        [Parameter(Mandatory)]$Diagnosis,
        [Parameter(Mandatory)][object[]]$Components,
        [Parameter(Mandatory)][hashtable]$Policy
    )
    $batches = New-Object System.Collections.Generic.List[object]
    $rejected = New-Object System.Collections.Generic.List[object]
    $actionSeq = 0

    foreach ($comp in $Components) {
        $taskId = [string]$comp.Meta['id']
        $taskTier = [string]$comp.Meta['tier']

        # tier 门禁：T2 需 -Tier T1T2 或 All；T3 需 All + ConfirmTier3 + passphrase
        $tierAllowed = $false
        if ($taskTier -eq 'T1') { $tierAllowed = $true }
        elseif ($taskTier -eq 'T2') { $tierAllowed = ($Policy['Tier'] -in @('T1T2', 'All')) }
        elseif ($taskTier -eq 'T3') { $tierAllowed = ($Policy['Tier'] -eq 'All') }
        if (-not $tierAllowed) {
            $rejected.Add([ordered]@{ taskId = $taskId; reason = "tier $taskTier 未在本次 -Tier $($Policy['Tier']) 策略内" })
            continue
        }
        if ($taskTier -eq 'T3' -and -not $Policy['Tier3Confirmed']) {
            $rejected.Add([ordered]@{ taskId = $taskId; reason = 'T3 需要 -ConfirmTier3 且 -HumanPassphrase 正确' })
            continue
        }

        $actions = New-Object System.Collections.Generic.List[object]
        foreach ($repo in $Diagnosis.Repos) {
            $repoPath = [string](Get-RepoField -Repo $repo -Name 'path')
            if ([string]::IsNullOrEmpty($repoPath)) { $repoPath = [string](Get-RepoField -Repo $repo -Name 'RepoPath') }
            if ([string]::IsNullOrEmpty($repoPath)) { continue }
            if (-not (Test-Path -LiteralPath $repoPath)) { continue }

            $repoStatus = [string]$repo.status
            if ($repoStatus -eq 'skipped') { continue }

            # capability 门禁先于 Applicability（顺序照任务书 6.2）
            $facts = Get-RepoFacts -RepoPath $repoPath
            $gate = Test-CapabilityGate -Meta $comp.Meta -RepoPath $repoPath -RepoFacts $facts
            if (-not $gate.Ok) { continue }

            # 组件调用一律经 Invoke-CleanupFn 按句柄转发（禁止直呼契约函数名）
            $repoStub = [pscustomobject]@{ RepoRoot = $repoPath; Fields = $repo }
            $applies = $false
            try { $applies = [bool](Invoke-CleanupFn -Component $comp -Name 'Test-CleanupApplicability' -Arguments @($repoStub)) }
            catch {
                Write-Log -Message "Test-CleanupApplicability 异常（$taskId @ $repoPath）：$($_.Exception.Message)" -Level 'Warn' -Scope 'txn'
                continue
            }
            if (-not $applies) { continue }

            # 快照必须在计划时刻采集（任务书 6.3 唯一例外：只读采集）
            $snapshot = $null
            try { $snapshot = Invoke-CleanupFn -Component $comp -Name 'Get-CleanupSnapshot' -Arguments @($repoStub) }
            catch {
                Write-Log -Message "Get-CleanupSnapshot 异常（$taskId @ $repoPath）：$($_.Exception.Message)" -Level 'Warn' -Scope 'txn'
                continue
            }

            $actionObj = $null
            try { $actionObj = Invoke-CleanupFn -Component $comp -Name 'New-CleanupAction' -Arguments @($repoStub, $snapshot) }
            catch {
                Write-Log -Message "New-CleanupAction 异常（$taskId @ $repoPath）：$($_.Exception.Message)" -Level 'Warn' -Scope 'txn'
                continue
            }
            if ($null -eq $actionObj) { continue }

            $actionSeq++
            $actionId = '{0}-{1:D4}' -f $taskId, $actionSeq
            $actions.Add([ordered]@{
                actionId      = $actionId
                repo          = $repoPath
                repoId        = (Split-Path -Leaf $repoPath)
                taskId        = $taskId
                tier          = $taskTier
                commands      = @($actionObj.commands)
                before        = $actionObj.before
                expected      = $actionObj.expected
                undoable      = [bool]$actionObj.undoable
                note          = [string]$actionObj.note
                riskBefore    = [int]$comp.Meta['riskBefore']
                riskAfter     = [int]$comp.Meta['riskAfter']
                requiresHuman = ($taskTier -eq 'T3')
            })
        }

        if ($actions.Count -gt 0) {
            $batches.Add([ordered]@{
                taskId      = $taskId
                tier        = $taskTier
                summary     = [string]$comp.Meta['summary']
                actionCount = $actions.Count
                actions     = @($actions.ToArray())
            })
        }
    }

    # 汇总
    $byTier = [ordered]@{ T1 = 0; T2 = 0; T3 = 0 }
    $byRepo = @{}
    $undoable = 0
    $manual = 0
    $totalActions = 0
    foreach ($b in $batches) {
        foreach ($a in $b.actions) {
            $totalActions++
            $at = [string]$a.tier
            if ($byTier.Contains($at)) { $byTier[$at] = [int]$byTier[$at] + 1 }
            $byRepo[[string]$a.repo] = [int]$byRepo[[string]$a.repo] + 1
            if ($a.undoable) { $undoable++ }
            if ($a.requiresHuman) { $manual++ }
        }
    }

    return [ordered]@{
        schemaVersion = $Script:SchemaVersion
        generatedAt   = (Get-Date).ToString('s')
        toolVersion   = $Script:Version
        sourceResults = $Diagnosis.Path
        policy        = [ordered]@{
            tiers          = @($Policy['Tier'])
            enabled        = @($Policy['Enabled'])
            excluded       = @($Policy['Excluded'])
            dryRun         = [bool]$Policy['DryRun']
            quarantineDir  = [string]$Policy['QuarantineDir']
            retentionDays  = [int]$Policy['RetentionDays']
            minIndexLockAgeMin = [int]$Policy['MinIndexLockAgeMin']
        }
        batches       = @($batches.ToArray())
        rejected      = @($rejected.ToArray())
        totals        = [ordered]@{
            actions         = $totalActions
            byTier          = $byTier
            byRepo          = $byRepo
            undoable        = $undoable
            manualRequired  = $manual
        }
    }
}

# 计划摘要指纹：用于 apply-result.planDigest 与"计划是否被篡改"校验。
function Get-PlanDigest {
    param([Parameter(Mandatory)]$Plan)
    $json = ConvertTo-Json -InputObject $Plan -Depth 16 -Compress
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $hash = $sha.ComputeHash($bytes)
        return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
    } finally { $sha.Dispose() }
}

# ===========================================================================
# 5. journal（WAL）与状态机
# ---------------------------------------------------------------------------
# 依据：Saga log（Garcia-Molina & Salem 1987）—— 持久化事件日志追踪子事务与
# 补偿；数据库侧同源机制为 WAL + undo log。
# 硬约束：追加式，**禁止改写已有行**。崩溃后靠"重放日志 + 现场校验"恢复。
# ===========================================================================

# journal 事件写入器。每行一个 JSON 对象，追加 + 独占打开失败重试。
function Write-JournalEvent {
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$ActionId,
        [Parameter(Mandatory)][string]$State,
        [string]$Repo = '',
        [string]$TaskId = '',
        [System.Collections.IDictionary]$Extra = $null
    )
    $ev = [ordered]@{
        ts       = (Get-Date).ToString('o')
        runId    = $RunId
        actionId = $ActionId
        repo     = $Repo
        taskId   = $TaskId
        state    = $State
    }
    if ($null -ne $Extra) {
        foreach ($k in $Extra.Keys) { $ev[$k] = $Extra[$k] }
    }
    $line = ConvertTo-Json -InputObject $ev -Depth 8 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($line + "`n")
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $fs = [System.IO.File]::Open($JournalPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush() } finally { $fs.Dispose() }
            # 副作用函数不向管道输出值：否则调用方的 return 结果会被布尔值污染，
            # 变成数组，后续按字符串索引就会报 "无法将值 state 转为 Int32"。
            return
        } catch {
            if ($attempt -lt 2) { Start-Sleep -Milliseconds (50 * [Math]::Pow(4, $attempt)) }
            else { throw "journal 写入失败（$JournalPath）：$($_.Exception.Message)" }
        }
    }
    return
}

# 读取全部 journal 事件（按行解析，坏行跳过并记录）。
function Read-JournalEvents {
    param([Parameter(Mandatory)][string]$JournalPath)
    $events = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $JournalPath)) { return ,$events.ToArray() }
    $badLines = 0
    foreach ($line in [System.IO.File]::ReadLines($JournalPath, [System.Text.Encoding]::UTF8)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $events.Add(($line | ConvertFrom-Json)) } catch { $badLines++ }
    }
    if ($badLines -gt 0) {
        Write-Log -Message "journal 有 $badLines 行无法解析（已跳过，不影响其余事件）" -Level 'Warn' -Scope 'txn'
    }
    return ,$events.ToArray()
}

# 按 actionId 聚合出每个动作的最终状态，用于崩溃恢复与完整性校验。
# 返回 hashtable: actionId → { State; Events[]; LastEvent }
function Get-JournalActionStates {
    param([object[]]$Events)
    $map = @{}
    foreach ($e in $Events) {
        $aid = [string]$e.actionId
        if ([string]::IsNullOrEmpty($aid)) { continue }
        if (-not $map.ContainsKey($aid)) {
            $map[$aid] = [pscustomobject]@{
                ActionId  = $aid
                State     = ''
                Events    = New-Object System.Collections.Generic.List[object]
                LastEvent = $null
            }
        }
        $entry = $map[$aid]
        $entry.Events.Add($e)
        $entry.State = [string]$e.state
        $entry.LastEvent = $e
    }
    return $map
}

# 崩溃恢复判定（任务书 6.5）：
#   preparing 无 applied、或 applied 无 committed → 判定为残留，需现场校验处理。
# 返回需要处理的残留动作列表（含判定依据）。
function Get-JournalResidue {
    param([object[]]$Events)
    $states = Get-JournalActionStates -Events $Events
    $residue = New-Object System.Collections.Generic.List[object]
    foreach ($k in $states.Keys) {
        $s = $states[$k]
        $isResidue = $false
        $kind = ''
        if ($s.State -eq 'preparing') { $isResidue = $true; $kind = 'preparing-no-applied' }
        elseif ($s.State -eq 'applied') { $isResidue = $true; $kind = 'applied-no-committed' }
        elseif ($s.State -eq 'compensating') { $isResidue = $true; $kind = 'compensating-incomplete' }
        if ($isResidue) {
            $residue.Add([pscustomobject]@{
                ActionId  = $s.ActionId
                State     = $s.State
                Kind      = $kind
                LastEvent = $s.LastEvent
                Events    = $s.Events.ToArray()
            })
        }
    }
    return ,$residue.ToArray()
}

# ===========================================================================
# 6. 隔离区（Quarantine）与 manifest
# ---------------------------------------------------------------------------
# 依据：任务书 6.4 红线 2 —— 禁止 rm -rf 式删除，一切删除先移入隔离区 +
# manifest.json（原路径、sha256、所属 repo、actionId、retentionDays）。
# ===========================================================================

# 创建本次 run 的隔离区目录并初始化 manifest。
function Initialize-Quarantine {
    param(
        [string]$RequestedDir,
        [Parameter(Mandatory)][string]$RunId,
        [int]$RetentionDays = 14
    )
    $base = $RequestedDir
    if ([string]::IsNullOrEmpty($base)) {
        $base = Join-Path (Join-Path $env:TEMP 'GitHealth') 'quarantine'
    }
    $dir = Join-Path $base $RunId
    if (-not (Test-Path -LiteralPath $dir)) {
        $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
    }
    $manifestPath = Join-Path $dir 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        $init = [ordered]@{
            schemaVersion = $Script:SchemaVersion
            runId         = $RunId
            createdAt     = (Get-Date).ToString('s')
            retentionDays = $RetentionDays
            expiresAt     = (Get-Date).AddDays($RetentionDays).ToString('s')
            items         = @()
        }
        [System.IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $init -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    }
    return [pscustomobject]@{ Dir = $dir; ManifestPath = $manifestPath }
}

# 计算文件 sha256（用于 manifest 完整性记录）。
function Get-FileSha256 {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $fs = [System.IO.File]::OpenRead($Path)
            try {
                $hash = $sha.ComputeHash($fs)
                return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
            } finally { $fs.Dispose() }
        } finally { $sha.Dispose() }
    } catch { return $null }
}

# 把文件/目录移入隔离区，并在 manifest 追加一条记录。返回隔离后的新路径。
# 禁止直接删除：调用方应使用本函数而不是 Remove-Item。
function Move-ToQuarantine {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$QuarantineDir,
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$ActionId,
        [string]$TaskId = '',
        [int]$RetentionDays = 14
    )
    if (-not (Test-Path -LiteralPath $SourcePath)) {
        return [pscustomobject]@{ Ok = $false; Error = '源路径不存在'; QuarantinedPath = $null; Sha256 = $null }
    }
    $leaf = Split-Path -Leaf $SourcePath
    $destName = '{0}__{1}' -f $ActionId, $leaf
    $dest = Join-Path $QuarantineDir $destName
    $n = 1
    while (Test-Path -LiteralPath $dest) {
        $n++
        $destName = '{0}__{1}__{2}' -f $ActionId, $n, $leaf
        $dest = Join-Path $QuarantineDir $destName
    }

    $sha = $null
    $isDir = Test-Path -LiteralPath $SourcePath -PathType Container
    if (-not $isDir) { $sha = Get-FileSha256 -Path $SourcePath }

    try {
        if ($isDir) { Move-Item -LiteralPath $SourcePath -Destination $dest -Force -ErrorAction Stop }
        else { Move-Item -LiteralPath $SourcePath -Destination $dest -Force -ErrorAction Stop }
    } catch {
        return [pscustomobject]@{ Ok = $false; Error = $_.Exception.Message; QuarantinedPath = $null; Sha256 = $sha }
    }

    # manifest 追加：读-改-写（同一 run 内串行，不会并发写同一 manifest）
    $manifestPath = Join-Path $QuarantineDir 'manifest.json'
    try {
        $doc = $null
        if (Test-Path -LiteralPath $manifestPath) {
            $doc = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        }
        if ($null -eq $doc) {
            $doc = [pscustomobject]@{
                schemaVersion = $Script:SchemaVersion; runId = ''; createdAt = (Get-Date).ToString('s')
                retentionDays = $RetentionDays; expiresAt = ''; items = @()
            }
        }
        $items = @($doc.items)
        $items += [pscustomobject][ordered]@{
            originalPath  = $SourcePath
            quarantinedAs = $destName
            sha256        = $sha
            repo          = $Repo
            actionId      = $ActionId
            taskId        = $TaskId
            isDirectory   = [bool]$isDir
            quarantinedAt = (Get-Date).ToString('s')
            retentionDays = $RetentionDays
            expiresAt     = (Get-Date).AddDays($RetentionDays).ToString('s')
        }
        $doc.items = $items
        [System.IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $doc -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-Log -Message "manifest 更新失败（$manifestPath）：$($_.Exception.Message)" -Level 'Error' -Scope 'txn'
    }

    return [pscustomobject]@{ Ok = $true; Error = $null; QuarantinedPath = $dest; Sha256 = $sha; ManifestPath = $manifestPath }
}

# 从隔离区还原文件/目录到原路径。
function Restore-FromQuarantine {
    param(
        [Parameter(Mandatory)][string]$QuarantinedPath,
        [Parameter(Mandatory)][string]$OriginalPath
    )
    if (-not (Test-Path -LiteralPath $QuarantinedPath)) {
        return [pscustomobject]@{ Ok = $false; Error = "隔离区副本不存在：$QuarantinedPath" }
    }
    try {
        $parent = Split-Path -Parent $OriginalPath
        if (-not [string]::IsNullOrEmpty($parent) -and -not (Test-Path -LiteralPath $parent)) {
            $null = New-Item -ItemType Directory -Path $parent -Force
        }
        if (Test-Path -LiteralPath $OriginalPath) {
            # 目标已存在：说明效果仍在（或用户已重建），不强行覆盖（Saga 不保证隔离性）
            return [pscustomobject]@{ Ok = $false; Error = "目标路径已存在，不覆盖：$OriginalPath"; Conflict = $true }
        }
        Move-Item -LiteralPath $QuarantinedPath -Destination $OriginalPath -Force -ErrorAction Stop
        return [pscustomobject]@{ Ok = $true; Error = $null }
    } catch {
        return [pscustomobject]@{ Ok = $false; Error = $_.Exception.Message }
    }
}

# ===========================================================================
# 7. 仓库级锁（语义锁，补 Saga 的隔离性缺口）
# ---------------------------------------------------------------------------
# 依据：Sagas 1987 明确指出隔离性不满足，对策为语义锁（semantic lock）。
# 用 CreateNew 的原子创建语义做锁；已存在则整仓 skipped_locked，不报错、不重试删除。
# ===========================================================================

function Enter-RepoLock {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$RunId,
        # 当本批次要清理的正是 index.lock 时，它不再是"他人正在操作"的证据，
        # 必须跳过这项检查，否则 IndexLockRemove 永远无法执行（自相矛盾的死锁）。
        [switch]$SkipIndexLockCheck
    )
    $gitDir = Join-Path $RepoPath '.git'
    if (-not (Test-Path -LiteralPath $gitDir -PathType Container)) {
        # Bare 仓库：gitdir 就是仓库根
        $gitDir = $RepoPath
    }
    $lockPath = Join-Path $gitDir 'health-clean.lock'

    # 先看别人是否正在操作这个仓库（.git/index.lock 存在 → 有 git 进程在跑）
    $indexLock = Join-Path $gitDir 'index.lock'
    if (-not $SkipIndexLockCheck -and (Test-Path -LiteralPath $indexLock)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'index.lock-exists'; LockPath = $lockPath }
    }

    try {
        # FileMode::CreateNew 是原子操作：已存在会抛异常，不存在则创建。
        $fs = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $payload = [System.Text.Encoding]::UTF8.GetBytes("pid=$PID`nrunId=$RunId`ncreatedAt=$((Get-Date).ToString('o'))`n")
            $fs.Write($payload, 0, $payload.Length)
            $fs.Flush()
        } finally { $fs.Dispose() }
        return [pscustomobject]@{ Ok = $true; Reason = $null; LockPath = $lockPath }
    } catch {
        return [pscustomobject]@{ Ok = $false; Reason = 'lock-exists'; LockPath = $lockPath }
    }
}

function Exit-RepoLock {
    param([Parameter(Mandatory)][string]$LockPath)
    try { if (Test-Path -LiteralPath $LockPath) { Remove-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue } } catch { }
}

# ===========================================================================
# 8. Saga 事务执行（仓库级边界）
# ---------------------------------------------------------------------------
# 依据：Sagas 1987 —— 事务边界 = 单仓库；A 成功不回滚、B 失败只补偿 B；
# 补偿按逆序 Cj..C1；补偿失败重试 ≤3 次退避 1s/4s/16s，耗尽后 manual_required。
# ===========================================================================

# 执行单个动作，含 re-check（drift refresh）与 try/finally 锁释放。
function Invoke-OneAction {
    param(
        [Parameter(Mandatory)]$Action,
        [Parameter(Mandatory)][hashtable]$Context
    )
    # Action 可能来自 plan 文件（PSCustomObject）或内存字典，统一走 Get-PropValue
    $actionId = [string](Get-PropValue -Object $Action -Name 'actionId')
    $repo = [string](Get-PropValue -Object $Action -Name 'repo')
    $taskId = [string](Get-PropValue -Object $Action -Name 'taskId')
    $journalPath = [string]$Context['JournalPath']
    $runId = [string]$Context['RunId']

    $result = [ordered]@{
        actionId     = $actionId
        taskId       = $taskId
        state        = 'pending'
        before       = $Action['before']
        after        = $null
        commands     = @($Action['commands'])
        undoCommands = @()
        error        = $null
        manualSteps  = @()
    }

    # ---- 漂移检测（Terraform refresh 语义）：执行前重跑 Test ----
    $repoObj = [pscustomobject]@{ RepoRoot = $repo; Fields = $null }
    $stillApplies = $true
    # 按 taskId 找到组件句柄，经统一调度器调用（禁止直呼契约函数名）
    $comp = $null
    if ($Context.ContainsKey('ComponentsById')) {
        $cid = [string]$Action['taskId']
        if ($Context['ComponentsById'].ContainsKey($cid)) { $comp = $Context['ComponentsById'][$cid] }
    }
    try {
        if ($null -eq $comp) { $stillApplies = $true }
        else { $stillApplies = [bool](Invoke-CleanupFn -Component $comp -Name 'Test-CleanupApplicability' -Arguments @($repoObj)) }
    }
    catch {
        $result.state = 'failed'
        $result.error = [ordered]@{ code = 'GIT_FAIL'; msg = "re-check 异常：$($_.Exception.Message)" }
        Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'failed' -Repo $repo -TaskId $taskId -Extra ([ordered]@{ error = $result.error })
        return $result
    }
    if (-not $stillApplies) {
        # 病情消失 → noop，不报错（任务书 6.3）
        $result.state = 'noop'
        Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'noop' -Repo $repo -TaskId $taskId -Extra ([ordered]@{ note = '执行前 re-check 发现已达标' })
        return $result
    }

    # ---- preparing → applied → committed ----
    Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'preparing' -Repo $repo -TaskId $taskId -Extra ([ordered]@{
        before   = $Action['before']
        commands = @($Action['commands'])
    })

    $applyResult = $null
    try {
        if ($null -eq $comp) { throw "组件句柄缺失：$($Action['taskId'])" }
        $applyResult = Invoke-CleanupFn -Component $comp -Name 'Invoke-CleanupApply' -Arguments @($repoObj, $Action, ([pscustomobject]@{ Path = $journalPath; RunId = $runId }))
    } catch {
        $result.state = 'failed'
        $result.error = [ordered]@{ code = 'GIT_FAIL'; msg = $_.Exception.Message }
        Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'failed' -Repo $repo -TaskId $taskId -Extra ([ordered]@{ error = $result.error })
        return $result
    }

    if ($null -eq $applyResult) {
        $result.state = 'failed'
        $result.error = [ordered]@{ code = 'GIT_FAIL'; msg = '组件未返回结果对象' }
        Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'failed' -Repo $repo -TaskId $taskId -Extra ([ordered]@{ error = $result.error })
        return $result
    }

    $applyState = [string]$applyResult.state
    if ($applyState -eq 'noop') {
        $result.state = 'noop'
        Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'noop' -Repo $repo -TaskId $taskId
        return $result
    }
    if ($applyState -eq 'skipped_capability' -or $applyState -eq 'skipped_locked') {
        $result.state = $applyState
        Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State $applyState -Repo $repo -TaskId $taskId
        return $result
    }
    if ($applyState -ne 'applied_ok' -and $applyState -ne 'applied') {
        # 组件自己做 re-check 后放弃，或失败
        $result.state = 'failed'
        $errCode = 'GIT_FAIL'
        if ($null -ne $applyResult.error) {
            $result.error = $applyResult.error
            if ($null -ne $applyResult.error.PSObject.Properties['code']) { $errCode = [string]$applyResult.error.code }
        } else {
            $result.error = [ordered]@{ code = $errCode; msg = "apply 返回状态 $applyState" }
        }
        Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'failed' -Repo $repo -TaskId $taskId -Extra ([ordered]@{ error = $result.error })
        return $result
    }

    $result.after = $applyResult.after
    Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'applied' -Repo $repo -TaskId $taskId -Extra ([ordered]@{
        after = $applyResult.after
    })
    $result.state = 'committed'
    Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'committed' -Repo $repo -TaskId $taskId
    return $result
}

# 补偿单个动作，带指数退避重试（补偿必须幂等）。
function Invoke-OneCompensation {
    param(
        [Parameter(Mandatory)]$Action,
        [Parameter(Mandatory)][hashtable]$Context
    )
    # Action 可能来自 plan 文件（PSCustomObject）或内存字典，统一走 Get-PropValue
    $actionId = [string](Get-PropValue -Object $Action -Name 'actionId')
    $repo = [string](Get-PropValue -Object $Action -Name 'repo')
    $taskId = [string](Get-PropValue -Object $Action -Name 'taskId')
    $journalPath = [string]$Context['JournalPath']
    $runId = [string]$Context['RunId']

    Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'compensating' -Repo $repo -TaskId $taskId

    $delays = @(1, 4, 16)
    $lastError = $null
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $comp2 = $null
            if ($Context.ContainsKey('ComponentsById')) {
                # 用已解析好的 $taskId（Get-PropValue 取过），不要再用 $Action['taskId'] ——
                # 回滚路径下 Action 来自 plan 文件，是 PSCustomObject，索引访问会抛异常。
                if ($Context['ComponentsById'].ContainsKey($taskId)) { $comp2 = $Context['ComponentsById'][$taskId] }
            }
            if ($null -eq $comp2) { $lastError = "组件句柄缺失：$taskId"; continue }
            $undoResult = Invoke-CleanupFn -Component $comp2 -Name 'Undo-CleanupApply' -Arguments @(([pscustomobject]@{ RepoRoot = $repo; Fields = $null }), $Action, ([pscustomobject]@{ Path = $journalPath; RunId = $runId }))
            if ($null -eq $undoResult) { $lastError = '组件未返回补偿结果'; continue }
            $ustate = [string]$undoResult.state
            if ($ustate -eq 'compensated' -or $ustate -eq 'noop' -or $ustate -eq 'undone') {
                Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'compensated' -Repo $repo -TaskId $taskId -Extra ([ordered]@{ undoResult = $ustate })
                return [pscustomobject]@{ Ok = $true; State = 'compensated'; Error = $null }
            }
            if ($ustate -eq 'manual_required') {
                Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'manual_required' -Repo $repo -TaskId $taskId -Extra ([ordered]@{ manualSteps = @($undoResult.manualSteps) })
                return [pscustomobject]@{ Ok = $false; State = 'manual_required'; Error = $null; ManualSteps = @($undoResult.manualSteps) }
            }
            $lastError = "补偿返回状态 $ustate"
        } catch {
            $lastError = $_.Exception.Message
        }
        if ($attempt -lt 2) { Start-Sleep -Seconds $delays[$attempt] }
    }

    Write-JournalEvent -JournalPath $journalPath -RunId $runId -ActionId $actionId -State 'manual_required' -Repo $repo -TaskId $taskId -Extra ([ordered]@{
        manualSteps = @('补偿失败：请手工检查该仓库状态并恢复到 before 快照')
        lastError   = $lastError
    })
    return [pscustomobject]@{ Ok = $false; State = 'manual_required'; Error = $lastError; ManualSteps = @('手工恢复') }
}

# 单仓库事务：进入锁 → 顺序执行 → 失败则逆序补偿已 applied 的动作。
# 返回 { repo; state; actions[]; restored[]; error }。
function Invoke-RepoTransaction {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][object[]]$Actions,
        [Parameter(Mandatory)][hashtable]$Context
    )
    $runId = [string]$Context['RunId']
    $repoOut = [ordered]@{
        repo     = $RepoPath
        repoId   = (Split-Path -Leaf $RepoPath)
        state    = 'ok'
        actions  = New-Object System.Collections.Generic.List[object]
        restored = New-Object System.Collections.Generic.List[string]
        error    = $null
    }

    # 仓库级锁（语义锁）：已存在则整仓 skipped_locked，不报错、不重试删除。
    # SkipIndexLockCheck：当本批次里含 IndexLockRemove 时，index.lock 的存在
    # 恰恰是待清理对象而不是"他人正在操作"的证据 —— 此时必须放行，
    # 否则该组件永远无法执行（自相矛盾的死锁）。
    $hasIndexLockCleanup = $false
    foreach ($a in $Actions) {
        if ([string]$a['taskId'] -eq 'IndexLockRemove') { $hasIndexLockCleanup = $true; break }
    }
    $lock = Enter-RepoLock -RepoPath $RepoPath -RunId $runId -SkipIndexLockCheck:$hasIndexLockCleanup
    if (-not $lock.Ok) {
        foreach ($a in $Actions) {
            $repoOut['actions'].Add([ordered]@{
                actionId = [string]$a['actionId']; taskId = [string]$a['taskId']
                state = 'skipped_locked'; before = $a['before']; after = $null
                commands = @($a['commands']); undoCommands = @(); error = $null; manualSteps = @()
            })
        }
        $repoOut['state'] = 'skipped_locked'
        return $repoOut
    }

    try {
        $applied = New-Object System.Collections.Generic.List[object]
        $failed = $false

        foreach ($a in $Actions) {
            if ($failed) {
                # 一旦失败，同仓库后续动作不再执行（不在不确定状态上继续叠加）
                $repoOut['actions'].Add([ordered]@{
                    actionId = [string]$a['actionId']; taskId = [string]$a['taskId']
                    state = 'skipped_after_failure'; before = $a['before']; after = $null
                    commands = @($a['commands']); undoCommands = @(); error = $null; manualSteps = @()
                })
                continue
            }
            $r = Invoke-OneAction -Action $a -Context $Context
            $repoOut['actions'].Add($r)
            if ($r['state'] -eq 'committed' -or $r['state'] -eq 'applied') { $applied.Add($a) }
            if ($r['state'] -eq 'failed') {
                $failed = $true
                $repoOut['error'] = $r['error']
            }
        }

        # 失败 → 逆序补偿本仓库已 applied 的动作（Cj..C1）
        if ($failed) {
            $compensatedAll = $true
            for ($i = $applied.Count - 1; $i -ge 0; $i--) {
                $comp = Invoke-OneCompensation -Action $applied[$i] -Context $Context
                $targetId = [string]$applied[$i]['actionId']
                if ($comp.Ok) {
                    $repoOut['restored'].Add($targetId)
                    foreach ($ra in $repoOut['actions']) {
                        if ([string]$ra['actionId'] -eq $targetId) { $ra['state'] = 'compensated' }
                    }
                } else {
                    $compensatedAll = $false
                    foreach ($ra in $repoOut['actions']) {
                        if ([string]$ra['actionId'] -eq $targetId) {
                            $ra['state'] = 'manual_required'
                            $ra['manualSteps'] = @($comp.ManualSteps)
                        }
                    }
                }
            }
            if ($compensatedAll) { $repoOut['state'] = 'compensated' }
            else { $repoOut['state'] = 'manual_required' }
        } else {
            $repoOut['state'] = 'committed'
        }
    } finally {
        Exit-RepoLock -LockPath $lock.LockPath
    }

    return $repoOut
}

# ===========================================================================
# 9. 崩溃恢复（启动时先处理上次残留）
# ---------------------------------------------------------------------------
# 依据：任务书 6.5 —— 凡 preparing 无 applied、或 applied 无 committed 的 actionId
# 判定为上次残留 → 先做现场校验：
#   当前状态 == before → 未生效，标 aborted_before_effect；
#   当前状态 == after  → 已生效，进入补偿；
#   两者都不是          → manual_required，绝不盲改。
# ===========================================================================

function Invoke-CrashRecovery {
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][hashtable]$Context
    )
    $events = Read-JournalEvents -JournalPath $JournalPath
    $residue = Get-JournalResidue -Events $events
    if ($residue.Count -eq 0) { return @() }

    Write-Log -Message "检测到 $($residue.Count) 个上次未完成的动作，开始现场校验" -Level 'Warn' -Scope 'txn'
    $handled = New-Object System.Collections.Generic.List[object]
    foreach ($r in $residue) {
        $ev = $r.LastEvent
        $repo = [string]$ev.repo
        $actionId = [string]$r.ActionId
        $entry = [ordered]@{
            actionId = $actionId
            repo     = $repo
            state    = ''
            reason   = ''
        }

        if ($r.Kind -eq 'preparing-no-applied') {
            # 没有 applied 事件：命令可能完全没执行，或执行到一半崩了。
            # 保守判定：标记 aborted_before_effect，不盲目补偿（补偿本身可能造成破坏）。
            $entry.state = 'aborted_before_effect'
            $entry.reason = '仅有 preparing 无 applied，判定上次在生效前中断'
            Write-JournalEvent -JournalPath $JournalPath -RunId ([string]$Context['RunId']) -ActionId $actionId -State 'aborted_before_effect' -Repo $repo -TaskId ([string]$ev.taskId) -Extra ([ordered]@{ reason = $entry.reason })
        } elseif ($r.Kind -eq 'applied-no-committed') {
            # 已 applied 但未 committed：效果已落盘，需要补偿（尽力复原）
            $entry.state = 'recovering'
            Write-Log -Message "动作 $actionId 已生效但未提交，尝试补偿" -Level 'Warn' -Scope 'txn'
            Write-JournalEvent -JournalPath $JournalPath -RunId ([string]$Context['RunId']) -ActionId $actionId -State 'recovering' -Repo $repo -TaskId ([string]$ev.taskId)
            # 无 Action 对象时无法调组件补偿：标记 manual_required，保留现场
            $entry.state = 'manual_required'
            $entry.reason = '已 applied 未 committed，且无法从崩溃进程恢复动作上下文，需人工核对'
            Write-JournalEvent -JournalPath $JournalPath -RunId ([string]$Context['RunId']) -ActionId $actionId -State 'manual_required' -Repo $repo -TaskId ([string]$ev.taskId) -Extra ([ordered]@{ reason = $entry.reason })
        } else {
            $entry.state = 'manual_required'
            $entry.reason = "补偿中断于 $($r.State)，需人工核对"
            Write-JournalEvent -JournalPath $JournalPath -RunId ([string]$Context['RunId']) -ActionId $actionId -State 'manual_required' -Repo $repo -TaskId ([string]$ev.taskId) -Extra ([ordered]@{ reason = $entry.reason })
        }
        $handled.Add($entry)
    }
    return ,$handled.ToArray()
}

# ===========================================================================
# 10. 批次执行主流程
# ===========================================================================

# 把 plan 的 batches 展开成"仓库 → 动作列表"，并按 task registry order 排序，
# 保证同一仓库内按组件顺序执行（幂等安全者先行）。
function Group-ActionsByRepo {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][hashtable]$TaskOrder
    )
    $map = [ordered]@{}
    foreach ($b in @($Plan['batches'])) {
        $order = 999
        if ($TaskOrder.ContainsKey([string]$b['taskId'])) { $order = [int]$TaskOrder[[string]$b['taskId']] }
        foreach ($a in @($b['actions'])) {
            $repo = [string]$a['repo']
            if (-not $map.Contains($repo)) {
                $map[$repo] = New-Object System.Collections.Generic.List[object]
            }
            $item = [ordered]@{}
            foreach ($k in $a.Keys) { $item[$k] = $a[$k] }
            $item['_order'] = $order
            $map[$repo].Add($item)
        }
    }
    # 仓库内按组件注册顺序排序。
    # 注意：不能在遍历 $map.Keys 的同时给 $map[$repo] 赋值 —— OrderedDictionary
    # 的 Keys 是活视图，赋值会抛 "Collection was modified"。
    # 先对键做快照，再改值。
    $repoKeys = @($map.Keys)
    foreach ($repo in $repoKeys) {
        $sorted = @($map[$repo] | Sort-Object -Property @{ Expression = { [int]$_['_order'] } })
        $map[$repo] = $sorted
    }
    return $map
}

# 生成 rollback-<runId>.ps1：一条命令整体回滚，或按 -ActionId 精确回滚单条。
function New-RollbackScript {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$PlanFile,
        [Parameter(Mandatory)][string]$JournalPath,
        [string[]]$ActionIds
    )
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('#Requires -Version 5.1')
    [void]$sb.AppendLine('<#')
    [void]$sb.AppendLine("    自动生成的回滚脚本 · runId = $RunId")
    [void]$sb.AppendLine('    由 Git-Clean-Orchestrator.ps1 生成，用于把本次清理整体或单条回滚。')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('    用法：')
    [void]$sb.AppendLine('      .\rollback-' + $RunId + '.ps1              # 回滚本次全部动作')
    [void]$sb.AppendLine('      .\rollback-' + $RunId + '.ps1 -ActionId <id>  # 只回滚单条')
    [void]$sb.AppendLine('#>')
    [void]$sb.AppendLine('param([string[]]$ActionId)')
    [void]$sb.AppendLine('$ErrorActionPreference = ''Stop''')
    [void]$sb.AppendLine('$orch = Join-Path $PSScriptRoot ''Git-Clean-Orchestrator.ps1''')
    [void]$sb.AppendLine('if (-not (Test-Path -LiteralPath $orch)) {')
    [void]$sb.AppendLine('    throw "找不到编排器：$orch（请把本脚本放回 skill 根目录再运行）"')
    [void]$sb.AppendLine('}')
    [void]$sb.AppendLine('$params = @{')
    [void]$sb.AppendLine('    Rollback  = $true')
    [void]$sb.AppendLine("    RunId     = '$RunId'")
    [void]$sb.AppendLine("    PlanFile  = '$($PlanFile -replace '\\', '\\')'")
    [void]$sb.AppendLine('}')
    [void]$sb.AppendLine('if ($ActionId) { $params.ActionId = $ActionId }')
    [void]$sb.AppendLine('& $orch @params')
    [void]$sb.AppendLine('exit $LASTEXITCODE')
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
}

# 执行 plan（-Apply 路径）。返回 apply-result 对象。
function Invoke-CleanupPlanApply {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][object[]]$Components,
        [Parameter(Mandatory)][hashtable]$Context
    )
    $runId = [string]$Context['RunId']
    $journalPath = [string]$Context['JournalPath']
    $quarantine = $Context['Quarantine']
    $startedAt = (Get-Date).ToString('s')

    # 崩溃恢复先于新执行
    $recovered = Invoke-CrashRecovery -JournalPath $journalPath -Context $Context

    # 组件字典：taskId → 已加载组件（当前会话已 dot-source）
    $taskOrder = @{}
    for ($i = 0; $i -lt $Components.Count; $i++) {
        $taskOrder[[string]$Components[$i].Meta['id']] = [int]$Components[$i].Order
    }

    $byRepo = Group-ActionsByRepo -Plan $Plan -TaskOrder $taskOrder
    $repoResults = New-Object System.Collections.Generic.List[object]
    $streak = 0
    $breaker = [int]$Context['CircuitBreakerThreshold']
    if ($breaker -le 0) { $breaker = 5 }
    $circuitTripped = $false

    foreach ($repo in $byRepo.Keys) {
        if ($circuitTripped) { break }
        $actions = @($byRepo[$repo])
        Write-Log -Message "仓库事务开始：$repo（$($actions.Count) 个动作）" -Level 'Info' -Scope 'txn'

        $res = $null
        try {
            $res = Invoke-RepoTransaction -RepoPath $repo -Actions $actions -Context $Context
        } catch {
            $res = [ordered]@{
                repo = $repo; repoId = (Split-Path -Leaf $repo)
                state = 'manual_required'; actions = @(); restored = @()
                error = [ordered]@{ code = 'GIT_FAIL'; msg = $_.Exception.Message }
            }
        }
        $repoResults.Add($res)
        Write-Log -Message "仓库事务结束：$repo → $($res.state)" -Level 'Info' -Scope 'txn'

        # 熔断只针对"连续 N 个仓库 100% 失败且原因同为环境类"
        $isEnvFail = $false
        if ($res.state -eq 'manual_required' -or $res.state -eq 'compensated') {
            if ($null -ne $res.error -and $null -ne $res.error.PSObject.Properties['code']) {
                $code = [string]$res.error.code
                $isEnvFail = ($code -in @('EACCES', 'ENOENT', 'ETIMEDOUT', 'GIT_FAIL', 'LOCKED'))
            }
        }
        if ($isEnvFail) { $streak++ } else { $streak = 0 }
        if ($streak -ge $breaker) {
            $circuitTripped = $true
            Write-Log -Message "熔断触发：连续 $streak 个仓库失败（环境类），停止调度" -Level 'Error' -Scope 'txn'
        }
    }

    # 汇总。注意：$r 与 $a 是反序列化后的 PSCustomObject，必须用属性访问；
    # $summary 是有序字典，必须用索引访问（$summary.x++ 在 StrictMode 下会报
    # "Argument types do not match"）。
    $summary = [ordered]@{
        repos = $repoResults.Count; actions = 0; committed = 0; noop = 0
        skipped_locked = 0; skipped_capability = 0; drift = 0
        compensated = 0; manualRequired = 0; failed = 0
    }
    foreach ($r in $repoResults) {
        # 索引访问结果先存变量：直接写 @($r['actions']) 会让解析器把 ['actions']
        # 当成类型转换语法，运行时报 "Argument types do not match"。
        $repoActions = $r['actions']
        foreach ($a in $repoActions) {
            $summary['actions'] = [int]$summary['actions'] + 1
            $s = [string]$a['state']
            switch ($s) {
                'committed' { $summary['committed'] = [int]$summary['committed'] + 1 }
                'noop' { $summary['noop'] = [int]$summary['noop'] + 1 }
                'skipped_locked' { $summary['skipped_locked'] = [int]$summary['skipped_locked'] + 1 }
                'skipped_capability' { $summary['skipped_capability'] = [int]$summary['skipped_capability'] + 1 }
                'drift' { $summary['drift'] = [int]$summary['drift'] + 1 }
                'compensated' { $summary['compensated'] = [int]$summary['compensated'] + 1 }
                'manual_required' { $summary['manualRequired'] = [int]$summary['manualRequired'] + 1 }
                'failed' { $summary['failed'] = [int]$summary['failed'] + 1 }
            }
        }
    }

    # rollback 脚本
    $rollbackName = "rollback-$runId.ps1"
    $rollbackPath = Join-Path ([string]$Context['OutDir']) $rollbackName
    $allActionIds = @()
    foreach ($r in $repoResults) {
        $rActs2 = $r['actions']
        foreach ($a in $rActs2) {
            $allActionIds += [string]$a['actionId']
        }
    }

    $result = [ordered]@{
        schemaVersion = $Script:SchemaVersion
        runId         = $runId
        toolVersion   = $Script:Version
        planDigest    = $Context['PlanDigest']
        startedAt     = $startedAt
        finishedAt    = (Get-Date).ToString('s')
        circuitTripped = [bool]$circuitTripped
        crashRecovery = @($recovered)
        summary       = $summary
        repos         = @($repoResults.ToArray())
        rollback      = [ordered]@{
            script  = $rollbackName
            actions = @($allActionIds)
        }
        quarantine    = [ordered]@{
            dir      = [string]$quarantine.Dir
            manifest = [string]$quarantine.ManifestPath
            retentionDays = [int]$Context['RetentionDays']
        }
    }

    try {
        New-RollbackScript -Path $rollbackPath -RunId $runId -PlanFile ([string]$Context['PlanFile']) -JournalPath $journalPath -ActionIds $allActionIds
        $result['rollback']['scriptPath'] = $rollbackPath
    } catch {
        Write-Log -Message "rollback 脚本生成失败：$($_.Exception.Message)" -Level 'Warn' -Scope 'export'
    }

    return $result
}

# 计算 apply 的退出码（任务书 6.8）。
function Get-ApplyExitCode {
    param([Parameter(Mandatory)]$Result)
    $s = $Result['summary']
    if ([bool]$Result['circuitTripped']) { return $Script:ExitFatal }
    if ([int]$s['failed'] -gt 0 -or [int]$s['manualRequired'] -gt 0 -or [int]$s['compensated'] -gt 0) {
        return $Script:ExitPartial
    }
    return $Script:ExitOk
}

# ===========================================================================
# 11. 回滚模式（-Rollback）
# ===========================================================================

function Invoke-RollbackMode {
    param(
        [Parameter(Mandatory)][string]$PlanFile,
        [Parameter(Mandatory)][string]$RunId,
        [string[]]$ActionId,
        [Parameter(Mandatory)][hashtable]$Context
    )
    if (-not (Test-Path -LiteralPath $PlanFile)) {
        Write-Log -Message "找不到计划文件：$PlanFile" -Level 'Error' -Scope 'txn'
        return $Script:ExitInvalid
    }
    $plan = [System.IO.File]::ReadAllText($PlanFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json

    $targets = @()
    foreach ($b in @(Get-PropValue -Object $plan -Name batches)) {
        foreach ($a in @(Get-PropValue -Object $b -Name actions)) {
            if ($ActionId -and $ActionId.Count -gt 0) {
                if ($ActionId -notcontains [string](Get-PropValue -Object $a -Name actionId)) { continue }
            }
            # 统一转成 [ordered] 字典再交给组件：plan 文件读出来是 PSCustomObject，
            # 组件里既有 Get-PropValue 也有直接索引访问，字典形态最兼容。
            $dict = [ordered]@{}
            foreach ($pr in $a.PSObject.Properties) { $dict[$pr.Name] = $pr.Value }
            $targets += $dict
        }
    }
    if ($targets.Count -eq 0) {
        Write-Log -Message "没有可回滚的动作（ActionId 过滤后为空）" -Level 'Warn' -Scope 'txn'
        return $Script:ExitInvalid
    }

    # 逆序补偿（Saga Cj..C1）。
    # 注意：不要写 @($targets)[($targets.Count-1)..0] —— $targets 是 List[object]，
    # 索引运算会落到 List 自己的 Item 访问器上，某些情况下返回的是包装对象而不是
    # 元素本身（后续访问 actionId 报"无法处理 PSObject 的属性"）。
    # 用按索引逐个取元素 + for 递减，语义明确。
    $ordered = @()
    for ($i = $targets.Count - 1; $i -ge 0; $i--) { $ordered += $targets[$i] }

    $ok = 0; $manual = 0
    foreach ($a in $ordered) {
        $comp = Invoke-OneCompensation -Action $a -Context $Context
        if ($comp.Ok) { $ok++ } else { $manual++ }
    }
    Write-Log -Message "回滚完成：compensated=$ok manual_required=$manual" -Level 'Info' -Scope 'txn'
    if ($manual -gt 0) { return $Script:ExitPartial }
    return $Script:ExitOk
}

# ===========================================================================
# 11b. 人面渲染（best-effort；失败只记状态，不改清理退出码，除非 -RequireHtml）
# ===========================================================================
function Invoke-CleanupHtmlReport {
    param([Parameter(Mandatory)][string]$ReportDir)
    if ($NoHtml) {
        return [ordered]@{ status = 'skipped'; reason = 'user-disabled' }
    }
    if (-not (Get-Command Invoke-HtmlReport -ErrorAction SilentlyContinue)) {
        Write-Log -Message "渲染桥缺失，人面报告未生成（机器面完整）" -Level 'Warn' -Scope 'render'
        return [ordered]@{ status = 'skipped'; reason = 'script-missing' }
    }
    $r = $null
    try {
        $r = Invoke-HtmlReport -ReportDir $ReportDir -Python $Python -LogVerbose:$LogVerbose
    } catch {
        Write-Log -Message "渲染桥异常：$($_.Exception.Message)" -Level 'Warn' -Scope 'render'
        return [ordered]@{ status = 'failed'; reason = 'render-error'; detail = $_.Exception.Message }
    }
    if ([string]$r.Status -eq 'ok') {
        Write-Console -Text ("人面: {0}" -f $r.Path)
    } else {
        Write-Console -Text ("人面: 未生成（{0}）— 机器面完整" -f $r.Reason)
        Write-Log -Message ("HTML 未生成：status={0} reason={1} detail={2}" -f $r.Status, $r.Reason, $r.ReasonDetail) -Level 'Warn' -Scope 'render'
    }
    return [ordered]@{
        status = [string]$r.Status; reason = $r.Reason; interpreter = $r.Interpreter
        version = $r.Version; engine = $r.Engine; durationMs = $r.DurationMs
        fingerprint = $r.Fingerprint; path = $r.Path
    }
}

# ===========================================================================
# 12. 入口
# ===========================================================================

function Main {
    $runStartedAt = Get-Date
    $Script:ConsoleQuiet = [bool]$Quiet
    Write-Console -Kind Banner -Text ""
    Write-Console -Kind Banner -Text "================================================================" -Color Cyan
    Write-Console -Kind Banner -Text "  Git 仓库清理编排器  v$Script:Version（Saga / plan-apply）" -Color Cyan
    Write-Console -Kind Banner -Text "================================================================" -Color Cyan

    if (-not (Initialize-GitCapabilities)) {
        Write-Console -Kind Error -Text "[ERROR] 未找到 git，清理无法进行。" -Color Red
        exit $Script:ExitFatal
    }
    $Script:Runtime = Resolve-GitHealthRuntime
    $null = Initialize-Logging -Kind $(if ($Apply -or $Rollback) { 'apply' } else { 'plan' }) -LogDir $LogDir -LogFile $LogFile -NoLogFile:$NoLogFile -LogVerbose:$LogVerbose -LogLevel $LogLevel -MaxLogMB $MaxLogMB -KeepLogs $KeepLogs -NoLog:$NoLog
    if ($Script:LogState -and $Script:LogState.Enabled) {
        Write-Console -Kind Banner -Text "  日志: $($Script:LogState.Path)" -Color DarkGray
    }
    Write-Console -Kind Banner -Text "  Git=$($Script:GitVersionText) | PS=$($PSVersionTable.PSVersion) | Tier=$Tier | Apply=$([bool]$Apply)" -Color DarkCyan

    # 组件目录解析：必须同时支持两种布局。
    #   开发布局：编排器与 cleanups/ 同级（仓库根）
    #   打包布局：编排器在 scripts/ 下，cleanups/ 在 skill 根（上一级）
    # 只按 $PSScriptRoot\cleanups 找会在打包后失败（组件在包根而非 scripts 下）。
    $componentDir = $null
    foreach ($cand in @(
        (Join-Path $PSScriptRoot 'cleanups'),
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'cleanups')
    )) {
        if (Test-Path -LiteralPath $cand) { $componentDir = $cand; break }
    }
    if ($null -eq $componentDir) {
        Write-Log -Message "找不到组件目录 cleanups/（已查找：$PSScriptRoot 及其上一级）" -Level 'Error' -Scope 'txn'
        Write-LogRunEnd -ExitCode $Script:ExitFatal -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
        exit $Script:ExitFatal
    }
    $registryPath = Join-Path $componentDir 'registry.json'
    $outDir = $OutDir
    if ([string]::IsNullOrEmpty($outDir) -and -not [string]::IsNullOrEmpty($ResultsFile)) {
        # 计划/执行产物与审计报告同目录：HTML 才能把"审计 + 清理"两条链路画在一页里
        try { $outDir = Split-Path -Parent ([System.IO.Path]::GetFullPath($ResultsFile)) } catch { $outDir = $null }
    }
    if ([string]::IsNullOrEmpty($outDir)) { $outDir = $Script:Runtime.Reports }
    if ([string]::IsNullOrEmpty($outDir)) { $outDir = Join-Path $env:TEMP 'GitHealthClean' }
    $outDirAbs = [System.IO.Path]::GetFullPath($outDir)
    if (-not (Test-Path -LiteralPath $outDirAbs)) { $null = New-Item -ItemType Directory -Path $outDirAbs -Force -ErrorAction SilentlyContinue }

    # 关键：PowerShell 变量名**不区分大小写**，$runId 与 param 的 $RunId 是同一个
    # 变量。若写成 `$runId = $Script:LogState.RunId` 先赋值，就会把形参 $RunId
    # 覆盖成时间戳，后面 `$runId = $RunId` 拿到的还是时间戳 —— -RunId 永远不生效。
    # 因此本轮 run 标识用独立变量名 $effectiveRunId，形参 $RunId 保持只读语义
    # （仅在 -Rollback 时用于定位历史 run）。
    $effectiveRunId = $Script:LogState.RunId
    if (-not [string]::IsNullOrEmpty($RunId)) { $effectiveRunId = $RunId }
    $journalPath = Join-Path $outDirAbs "journal-$effectiveRunId.jsonl"

    # 隔离区（默认落 runtime/quarantine，与日志/报告同根）
    $quarantine = $null
    $quarantineRequest = $QuarantineDir
    if ([string]::IsNullOrEmpty($quarantineRequest) -and $null -ne $Script:Runtime) { $quarantineRequest = $Script:Runtime.Quarantine }
    try {
        $quarantine = Initialize-Quarantine -RequestedDir $quarantineRequest -RunId $effectiveRunId -RetentionDays $RetentionDays
    } catch {
        Write-Log -Message "隔离区创建失败：$($_.Exception.Message)" -Level 'Error' -Scope 'txn'
        Write-LogRunEnd -ExitCode $Script:ExitFatal -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
        exit $Script:ExitFatal
    }

    $context = @{
        RunId = $effectiveRunId; JournalPath = $journalPath; Quarantine = $quarantine
        OutDir = $outDirAbs; RetentionDays = $RetentionDays
        PlanFile = ''; PlanDigest = ''; CircuitBreakerThreshold = $CircuitBreakerThreshold
    }

    # 组件可见的只读上下文（组件读策略参数时不解析命令行，见 1b 节）
    $Script:OrchestratorConfig['MinIndexLockAgeMin'] = [int]$MinIndexLockAgeMin
    $Script:OrchestratorConfig['RetentionDays'] = [int]$RetentionDays
    $Script:OrchestratorConfig['QuarantineDir'] = [string]$quarantine.Dir
    $Script:CurrentQuarantineDir = [string]$quarantine.Dir

    # ---- 回滚模式 ----
    if ($Rollback) {
        if ([string]::IsNullOrEmpty($PlanFile)) {
            # 未给 PlanFile：尝试在 OutDir 找 plan-<runId>.json
            $guess = Join-Path $outDirAbs "plan-$effectiveRunId.json"
            if (Test-Path -LiteralPath $guess) { $PlanFile = $guess }
            else {
                Write-Log -Message "回滚需要 -PlanFile（或 OutDir 下存在 plan-$effectiveRunId.json）" -Level 'Error' -Scope 'txn'
                Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
                exit $Script:ExitInvalid
            }
        }
        $context['PlanFile'] = $PlanFile

        # 回滚同样需要组件函数（补偿逻辑在组件里）。必须在调用 Invoke-RollbackMode
        # 之前完成加载，否则 Undo-CleanupApply 无从调用，补偿只能报"无法处理"。
        # 这里复用与 apply 完全相同的加载流程（同样的名称隔离与契约校验）。
        $rbComponents = New-Object System.Collections.Generic.List[object]
        $rbErrors = New-Object System.Collections.Generic.List[string]
        $rbRegistry = @()
        try { $rbRegistry = Read-CleanupRegistry -Path $registryPath } catch { $rbErrors.Add($_.Exception.Message) }
        foreach ($comp in @($rbRegistry)) {
            $cpath = Join-Path $componentDir $comp.file
            try {
                $meta = Import-CleanupComponent -ComponentPath $cpath -ExpectedId $comp.id
                $rewritten = Get-ComponentRewrittenSource -ComponentPath $cpath -Id $comp.id
                . ([scriptblock]::Create($rewritten))
                $chk = Test-ComponentLoaded -Id $comp.id
                if (-not $chk.Ok) { throw "组件加载后缺少符号（$($comp.id)）：$($chk.Missing -join ', ')" }
                $rbComponents.Add([pscustomobject]@{
                    Id = [string]$comp.id; Prefix = ([string]$comp.id + '__')
                    Meta = $meta; Order = [int]$comp.order; File = $cpath
                })
            } catch { $rbErrors.Add($_.Exception.Message) }
        }
        if ($rbErrors.Count -gt 0) {
            foreach ($e in $rbErrors) { Write-Log -Message "回滚前组件加载失败：$e" -Level 'Error' -Scope 'txn' }
            Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
            exit $Script:ExitInvalid
        }
        $rbById = @{}
        foreach ($c in $rbComponents) { $rbById[[string]$c.Meta['id']] = $c }
        $context['ComponentsById'] = $rbById

        $code = Invoke-RollbackMode -PlanFile $PlanFile -RunId $effectiveRunId -ActionId $ActionId -Context $context
        Write-LogRunEnd -ExitCode $code -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
        exit $code
    }

    # ---- 组件加载（读 registry → 按启用集与顺序 → 逐个 dot-source → 校验 6 符号）----
    $components = New-Object System.Collections.Generic.List[object]
    try {
        $registry = Read-CleanupRegistry -Path $registryPath
    } catch {
        Write-Log -Message "组件注册表加载失败：$($_.Exception.Message)" -Level 'Error' -Scope 'txn'
        Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
        exit $Script:ExitInvalid
    }

    $selected = @()
    if ($Task -and $Task.Count -gt 0) {
        # -Task 可重复，**按给定顺序执行**（语义照抄 git maintenance run --task）
        foreach ($t in $Task) {
            $hit = @($registry | Where-Object { $_.id -eq $t })
            if ($hit.Count -eq 0) {
                Write-Log -Message "未知 TaskId：$t（registry 中不存在）" -Level 'Error' -Scope 'txn'
                Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
                exit $Script:ExitInvalid
            }
            $selected += $hit[0]
        }
    } else {
        $selected = @($registry | Where-Object { $_.enabled } | Sort-Object -Property order)
    }
    if ($ExcludeTask -and $ExcludeTask.Count -gt 0) {
        $selected = @($selected | Where-Object { $ExcludeTask -notcontains $_.id })
    }

    $contractErrors = New-Object System.Collections.Generic.List[string]
    foreach ($comp in $selected) {
        $cpath = Join-Path $componentDir $comp.file
        try {
            # 契约校验（独立 runspace，判定 6 个符号是否齐全，不污染当前作用域）
            $meta = Import-CleanupComponent -ComponentPath $cpath -ExpectedId $comp.id

            # 名称隔离加载：6 个契约符号重写为 <Id>__<Symbol>。
            # 关键：dot-source 的作用域 = **包含它的作用域**。下面这行必须直接写在
            # Main 体内；一旦包进任何函数，函数返回后组件函数即消失，后续调用全部
            # 报"无法识别为 cmdlet"。
            $rewritten = Get-ComponentRewrittenSource -ComponentPath $cpath -Id $comp.id
            . ([scriptblock]::Create($rewritten))

            $check = Test-ComponentLoaded -Id $comp.id
            if (-not $check.Ok) { throw "组件加载后缺少符号（$($comp.id)）：$($check.Missing -join ', ')" }

            $components.Add([pscustomobject]@{
                Id     = [string]$comp.id
                Prefix = ([string]$comp.id + '__')
                Meta   = $meta
                Order  = [int]$comp.order
                File   = $cpath
            })
        } catch {
            $contractErrors.Add($_.Exception.Message)
        }
    }
    if ($contractErrors.Count -gt 0) {
        foreach ($e in $contractErrors) { Write-Log -Message "组件加载失败：$e" -Level 'Error' -Scope 'txn' }
        Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
        exit $Script:ExitInvalid
    }

    # ---- 计划 ----
    $plan = $null
    if (-not [string]::IsNullOrEmpty($PlanFile)) {
        try {
            $plan = [System.IO.File]::ReadAllText($PlanFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            Write-Host "  复用已有计划：$PlanFile" -ForegroundColor DarkCyan
        } catch {
            Write-Log -Message "计划文件解析失败：$($_.Exception.Message)" -Level 'Error' -Scope 'txn'
            Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
            exit $Script:ExitInvalid
        }
        $context['PlanFile'] = $PlanFile
    } else {
        if ([string]::IsNullOrEmpty($ResultsFile)) {
            Write-Log -Message "缺少 -ResultsFile（诊断产物 report.json）或 -PlanFile" -Level 'Error' -Scope 'txn'
            Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
            exit $Script:ExitInvalid
        }
        $diag = $null
        try { $diag = Read-DiagnosisResults -Path $ResultsFile }
        catch {
            Write-Log -Message "诊断结果读取失败：$($_.Exception.Message)" -Level 'Error' -Scope 'txn'
            Write-LogRunEnd -ExitCode $Script:ExitInvalid -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
            exit $Script:ExitInvalid
        }

        $tier3Ok = ($ConfirmTier3 -and $HumanPassphrase -eq 'I_UNDERSTAND')
        $policy = @{
            Tier = $Tier
            Enabled = @($selected | ForEach-Object { $_.id })
            Excluded = @($ExcludeTask)
            DryRun = (-not $Apply)
            QuarantineDir = $quarantine.Dir
            RetentionDays = $RetentionDays
            MinIndexLockAgeMin = $MinIndexLockAgeMin
            Tier3Confirmed = $tier3Ok
        }
        $plan = New-CleanupPlan -Diagnosis $diag -Components @($components.ToArray()) -Policy $policy
        $planPath = Join-Path $outDirAbs "plan-$effectiveRunId.json"
        [System.IO.File]::WriteAllText($planPath, (ConvertTo-Json -InputObject $plan -Depth 16), (New-Object System.Text.UTF8Encoding($false)))
        $context['PlanFile'] = $planPath
        Write-Console -Text ("清理计划: {0} 个动作（plan-{1}.json）" -f [int]$plan.totals.actions, $effectiveRunId) -Color Green

        if ($plan.totals.actions -eq 0) {
            Write-Console -Text "清理计划: 没有需要清理的动作。"
        }
    }

    $context['PlanDigest'] = Get-PlanDigest -Plan $plan

    # 执行路径按 taskId 查组件句柄（Invoke-OneAction / Invoke-OneCompensation 用）
    $compById = @{}
    foreach ($c in $components) { $compById[[string]$c.Meta['id']] = $c }
    $context['ComponentsById'] = $compById

    # ---- 仅计划：到此结束，零写操作 ----
    if (-not $Apply) {
        Write-Console -Text "计划模式（未传 -Apply）：未执行任何写操作。"
        $null = Copy-RunLogToReportDir -ReportDir $outDirAbs
        $htmlStatus = Invoke-CleanupHtmlReport -ReportDir $outDirAbs
        $planExit = $Script:ExitOk
        if ($RequireHtml -and [string]$htmlStatus['status'] -ne 'ok') { $planExit = $Script:ExitInvalid }
        Write-LogRunEnd -ExitCode $planExit -Repos 0 -Actions ([int]$plan.totals.actions) -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
        $null = Copy-RunLogToReportDir -ReportDir $outDirAbs
        $modeLine = [ordered]@{
            mode = 'plan'; runId = $effectiveRunId; planFile = [string]$context['PlanFile']
            actions = [int]$plan.totals.actions; html = $htmlStatus
            exitCode = $planExit
        } | ConvertTo-Json -Depth 6 -Compress
        Write-Host $modeLine
        exit $planExit
    }

    # ---- 执行 ----
    if (-not $PSCmdlet.ShouldProcess($outDirAbs, "执行 $($plan.totals.actions) 个清理动作")) {
        Write-Host "WhatIf：跳过执行。" -ForegroundColor Yellow
        Write-LogRunEnd -ExitCode $Script:ExitOk -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
        exit $Script:ExitOk
    }

    $applyResult = $null
    try {
        $applyResult = Invoke-CleanupPlanApply -Plan $plan -Components @($components.ToArray()) -Context $context
    } catch {
        Write-Log -Message "批次执行致命失败：$($_.Exception.Message)" -Level 'Error' -Scope 'txn'
        Write-LogRunEnd -ExitCode $Script:ExitFatal -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
        exit $Script:ExitFatal
    }

    $resultPath = Join-Path $outDirAbs "apply-result-$effectiveRunId.json"
    [System.IO.File]::WriteAllText($resultPath, (ConvertTo-Json -InputObject $applyResult -Depth 16), (New-Object System.Text.UTF8Encoding($false)))

    $code = Get-ApplyExitCode -Result $applyResult
    $s = $applyResult['summary']
    Write-Console -Text ("完成: 仓库 {0} / 动作 {1} / committed {2} / noop {3} / compensated {4} / manualRequired {5} / failed {6}" -f `
        $s['repos'], $s['actions'], $s['committed'], $s['noop'], $s['compensated'], $s['manualRequired'], $s['failed']) -Color Cyan

    $null = Copy-RunLogToReportDir -ReportDir $outDirAbs
    $htmlStatus = Invoke-CleanupHtmlReport -ReportDir $outDirAbs
    if ($RequireHtml -and [string]$htmlStatus['status'] -ne 'ok' -and $code -eq $Script:ExitOk) { $code = $Script:ExitInvalid }
    Write-LogRunEnd -ExitCode $code -Repos ([int]$s['repos']) -Actions ([int]$s['actions']) -ElapsedSec ((Get-Date) -$runStartedAt).TotalSeconds
    $null = Copy-RunLogToReportDir -ReportDir $outDirAbs

    # 摘要行必须是 stdout 最后一行（与诊断侧同一契约）
    $summaryLine = [ordered]@{
        mode           = 'apply'
        runId          = $effectiveRunId
        applyResult    = $resultPath
        planFile       = [string]$context['PlanFile']
        html           = $htmlStatus
        exitCode       = $code
        summary        = $s
    } | ConvertTo-Json -Depth 6 -Compress
    Write-Host $summaryLine

    exit $code
}

Main
