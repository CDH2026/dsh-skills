#Requires -Version 5.1
<#
.SYNOPSIS
    Python 解释器探测（任务书 5.1 · C1/C6）。只被 render/Invoke-HtmlReport.ps1 dot-source。

.DESCRIPTION
    探测顺序：-Python 显式值 → 会话缓存 → py → python → python3。
    两条硬规则：
      1. **排除 WindowsApps 存根**：`Get-Command python` 会命中 Microsoft Store 的
         App execution alias（文件存在但一跑就唤起商店），因此路径含 WindowsApps 的
         候选直接判 store-stub，不进实跑校验。
      2. **必须实跑校验**：`-c "import sys;sys.exit(0)"` 退出码 0 才算可用（A16）。
    探测结果缓存到脚本作用域（含版本），整个 run 只付出一次成本（C6）。
#>

$Script:GitHealthPythonCache = $null
$Script:GitHealthPythonProbeCount = 0

function ConvertTo-WinArg {
    # Windows CommandLineToArgvW 引号规则的保守实现（PS 5.1 没有 ProcessStartInfo.ArgumentList）。
    # 规则：整段加引号；引号前的连续反斜杠翻倍；引号本身用 \" 转义。
    param([AllowEmptyString()][string]$Value)
    if ($null -eq $Value) { $Value = '' }
    if ($Value -eq '') { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $bs = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq [char]'\') { $bs++; continue }
        if ($ch -eq [char]'"') {
            [void]$sb.Append(('\' * (2 * $bs + 1)))
            [void]$sb.Append('"')
            $bs = 0
            continue
        }
        if ($bs -gt 0) { [void]$sb.Append(('\' * $bs)); $bs = 0 }
        [void]$sb.Append($ch)
    }
    if ($bs -gt 0) { [void]$sb.Append(('\' * (2 * $bs))) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-PythonProbeProcess {
    # 受控子进程：实跑校验与版本探测共用（超时即 Kill，绝不让探测挂住整个诊断）。
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutSec = 8
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $PSScriptRoot
    if ($null -ne $psi.PSObject.Properties['ArgumentList']) {
        foreach ($a in $Arguments) { [void]$psi.ArgumentList.Add([string]$a) }
    } else {
        $psi.Arguments = (($Arguments | ForEach-Object { ConvertTo-WinArg ([string]$_) }) -join ' ')
    }
    try { [void]$psi.EnvironmentVariables.Remove('PYTHONPATH') } catch { }
    $psi.EnvironmentVariables['PYTHONUTF8'] = '1'
    $psi.EnvironmentVariables['PYTHONIOENCODING'] = 'utf-8'

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    $outTask = $null
    $errTask = $null
    [void]$p.Start()
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch { }
        try { [void]$p.WaitForExit(3000) } catch { }
        return [pscustomobject]@{ ExitCode = -1; TimedOut = $true; StdOut = ''; StdErr = '' }
    }
    $out = ''
    $err = ''
    try { $out = $outTask.Result } catch { }
    try { $err = $errTask.Result } catch { }
    return [pscustomobject]@{ ExitCode = [int]$p.ExitCode; TimedOut = $false; StdOut = [string]$out; StdErr = [string]$err }
}

function Test-PythonCandidate {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [string[]]$Prefix = @()
    )
    $Script:GitHealthPythonProbeCount++
    $args = @()
    $args += $Prefix
    $args += @('-c', 'import sys;sys.exit(0)')
    $probe = Invoke-PythonProbeProcess -Exe $Exe -Arguments $args -TimeoutSec 8
    if ($probe.TimedOut -or $probe.ExitCode -ne 0) { return $null }
    $Script:GitHealthPythonProbeCount++
    $vargs = @()
    $vargs += $Prefix
    $vargs += @('-c', "import sys;print('%d.%d.%d' % sys.version_info[:3])")
    $ver = Invoke-PythonProbeProcess -Exe $Exe -Arguments $vargs -TimeoutSec 8
    $version = 'unknown'
    if (-not $ver.TimedOut -and $ver.ExitCode -eq 0) { $version = ($ver.StdOut.Trim()) }
    return [pscustomobject]@{ Path = $Exe; Version = $version }
}

<#
.SYNOPSIS
    返回 { Status='ok'|'skipped'; Reason; Path; Version; Name }。
    Reason 枚举：no-interpreter | store-stub | invalid-explicit。
#>
function Find-GitHealthPython {
    param([string]$Explicit)

    # 1. 显式指定：绕过探测，但同样实跑校验（写错路径必须立刻可见）
    if (-not [string]::IsNullOrEmpty($Explicit)) {
        $cand = $null
        try {
            if (Test-Path -LiteralPath $Explicit -PathType Leaf) { $cand = (Resolve-Path -LiteralPath $Explicit).Path }
        } catch { $cand = $null }
        if ($null -eq $cand) {
            $cmd = Get-Command $Explicit -ErrorAction SilentlyContinue
            if ($cmd) { $cand = $cmd.Source }
        }
        if ($null -eq $cand) {
            return [pscustomobject]@{ Status = 'skipped'; Reason = 'invalid-explicit'; Path = $Explicit; Version = $null; Name = $null }
        }
        $ok = Test-PythonCandidate -Exe $cand
        if ($null -eq $ok) {
            return [pscustomobject]@{ Status = 'skipped'; Reason = 'invalid-explicit'; Path = $cand; Version = $null; Name = $null }
        }
        $res = [pscustomobject]@{ Status = 'ok'; Reason = $null; Path = $ok.Path; Version = $ok.Version; Name = (Split-Path -Leaf $ok.Path) }
        $Script:GitHealthPythonCache = $res
        return $res
    }

    # 2. 会话缓存（C6：一次 run 只探测一遍）
    if ($null -ne $Script:GitHealthPythonCache) { return $Script:GitHealthPythonCache }

    # 3. 候选枚举：py → python → python3
    $sawStoreStub = $false
    $candidates = @(
        @{ Name = 'py'; Prefix = @('-3') },
        @{ Name = 'python'; Prefix = @() },
        @{ Name = 'python3'; Prefix = @() }
    )
    foreach ($c in $candidates) {
        $cmd = Get-Command $c.Name -ErrorAction SilentlyContinue
        if ($null -eq $cmd) { continue }
        $exe = [string]$cmd.Source
        if ([string]::IsNullOrEmpty($exe)) { $exe = [string]$cmd.Definition }
        # C1：WindowsApps 下的 python.exe 是 App execution alias 存根
        if ($exe -match '(?i)[\\/]WindowsApps[\\/]') { $sawStoreStub = $true; continue }
        $ok = Test-PythonCandidate -Exe $exe -Prefix $c.Prefix
        if ($null -eq $ok) { continue }
        $res = [pscustomobject]@{ Status = 'ok'; Reason = $null; Path = $ok.Path; Version = $ok.Version; Name = $c.Name }
        $Script:GitHealthPythonCache = $res
        return $res
    }

    $reason = 'no-interpreter'
    if ($sawStoreStub) { $reason = 'store-stub' }
    $res = [pscustomobject]@{ Status = 'skipped'; Reason = $reason; Path = $null; Version = $null; Name = $null }
    $Script:GitHealthPythonCache = $res
    return $res
}
