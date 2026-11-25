<#
.SYNOPSIS
    Git 仓库健康诊断入口 shim（单内核 + 运行时能力探测 + 双入口）。

.DESCRIPTION
    唯一内核是同目录的 Git-Repo-Health-Diagnostic.ps1，本文件只做两件事：
      1. 探测 pwsh 7：在 Windows PowerShell 5.1 下若存在 pwsh，则自动重入，
         以获得长路径支持、分层编译（快 2-5 倍）与 utf8BOM 导出；
      2. 直接把参数原样转交给内核宿主进程（$args 不做 PowerShell 形参绑定，
         因此 -Format Csv / -ScanPath D:\Work 等令牌不会在 5.1 下绑错位置）。

.EXAMPLE
    .\git-health.ps1 -ScanPath D:\Work -Format Both

.EXAMPLE
    # 强制使用当前宿主（不重入）
    .\git-health.ps1 -NoReenter -ScanPath D:\Work
#>
$ErrorActionPreference = 'Stop'

$kernel = Join-Path $PSScriptRoot 'Git-Repo-Health-Diagnostic.ps1'
if (-not (Test-Path -LiteralPath $kernel -PathType Leaf)) {
    Write-Host "[ERROR] 找不到内核脚本：$kernel" -ForegroundColor Red
    exit 1
}

# $args 是 -File 调用下未经绑定的原始令牌；去掉 shim 自己的 -NoReenter 后原样透传。
$kernelArgs = New-Object System.Collections.Generic.List[string]
$noReenter = $false
foreach ($a in $args) {
    $s = [string]$a
    if ($s -eq '-NoReenter') { $noReenter = $true; continue }
    $kernelArgs.Add($s)
}
$passArgs = $kernelArgs.ToArray()

$hostExe = (Get-Process -Id $PID).Path
if ([string]::IsNullOrEmpty($hostExe)) { $hostExe = 'powershell.exe' }

if (-not $noReenter -and $PSVersionTable.PSVersion.Major -lt 7) {
    $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($pwsh) {
        Write-Host "[shim] 检测到 PowerShell 7（$($pwsh.Source)），自动重入以避免 5.1 的长路径/编码降级" -ForegroundColor DarkCyan
        $hostExe = $pwsh.Source
    } else {
        Write-Host "[shim] 未找到 pwsh 7，使用当前 Windows PowerShell 5.1 运行（将自动降级）" -ForegroundColor Yellow
    }
}

& $hostExe -NoProfile -ExecutionPolicy Bypass -File $kernel @passArgs
exit $LASTEXITCODE
