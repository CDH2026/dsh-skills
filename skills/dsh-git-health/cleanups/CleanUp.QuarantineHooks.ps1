<#
.SYNOPSIS
    CleanUp.QuarantineHooks —— 把可疑 hooks 移入 .git/hooks-quarantine/。

.DESCRIPTION
    关联维度：D16（Hooks）。Tier：T2（需快照兜底）。

    "可疑"的判定（保守，只移真正可疑的）：
      * 非 git 官方示例（不带 .sample 后缀）；
      * 内含网络下载、凭据读取、或明显的混淆特征。

    绝不删除：移入 .git/hooks-quarantine/，并保留原文件名与 mtime。

    安全边界（任务书 10 节清理侧模糊点）：
      * core.hooksPath 指向仓库外时**必须拒绝** —— 那时 hooks 不在 .git/hooks，
        盲目移动会动到仓库外的文件。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'QuarantineHooks'
        name          = '隔离可疑 hooks'
        tier          = 'T2'
        dimensions    = @('D16')
        appliesWhen   = '存在非示例的可疑 hooks（且 core.hooksPath 未指向仓库外）'
        reversible    = 'yes'
        riskBefore    = 30
        riskAfter     = 10
        requiresCapabilities = @('not-bare')
        minGitVersion = '2.0'
        summary       = 'hooks 会在你每次 commit/checkout 时自动执行任意代码，是不易察觉的持久化入口'
        order         = 70
    }
}

# 定位 hooks 目录。返回 { Dir; IsExternal; HooksPath }。
function Get-HooksDirInfo {
    param([Parameter(Mandatory)][string]$RepoPath)
    $info = [pscustomobject]@{ Dir = $null; IsExternal = $false; HooksPath = $null }

    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('config', '--get', 'core.hooksPath') -TimeoutSec 15
    if ($r.Ok -and ([string]$r.StdOut).Trim() -ne '') {
        $hp = ([string]$r.StdOut).Trim()
        $info.HooksPath = $hp
        # cache 写法（$GIT_DIR/hooks）视为仓库内；其余按路径解析
        if ($hp -eq '$GIT_DIR/hooks' -or $hp -eq '.git/hooks') {
            $info.Dir = Join-Path $RepoPath '.git\hooks'
            return $info
        }
        if ([System.IO.Path]::IsPathRooted($hp)) { $info.Dir = $hp }
        else { $info.Dir = [System.IO.Path]::GetFullPath((Join-Path $RepoPath $hp)) }
        # 判断是否在仓库内（在 .git 之外 → external）
        $gitDirAbs = [System.IO.Path]::GetFullPath((Join-Path $RepoPath '.git'))
        $dirAbs = [System.IO.Path]::GetFullPath($info.Dir)
        if (-not $dirAbs.StartsWith($gitDirAbs, [System.StringComparison]::OrdinalIgnoreCase)) {
            $info.IsExternal = $true
        }
        return $info
    }

    $info.Dir = Join-Path $RepoPath '.git\hooks'
    return $info
}

# 判断一个 hook 文件是否可疑。只读。
function Test-SuspiciousHook {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $fi = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($fi.Length -gt 512KB) { return $false }   # 超大文件跳过，避免拖慢
        $content = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    } catch { return $false }

    # 判定标准（保守，只抓真正的执行/外联行为，不抓注释里提到关键词）：
    #   * 远程下载后立即执行（curl|sh / wget|sh）
    #   * 编码后执行（base64 -d | sh、-EncodedCommand、IEX）
    #   * 读取 SSH 私钥并外发
    #   * 挖矿 / 反弹 shell
    # 放宽关键词会制造大量假阳性，把正常 hook 也挪走 —— 那比不做更糟。
    $patterns = @(
        '(?:curl|wget)\s+[^|\r\n]+\|\s*(?:ba)?sh',
        '(?:curl|wget)\s+[^|\r\n]+\|\s*python',
        'base64\s+(?:-d|--decode)[^|\r\n]*\|',
        'FromBase64String.*(?:Invoke-Expression|iex|&)',
        '(?:Invoke-WebRequest|iwr|irm)[^;]*\|\s*(?:Invoke-Expression|iex)',
        'powershell(?:\.exe)?\s+(?:-\w+\s+)*-e(?:nc|ncodedcommand)\s',
        'cat\s+[^\r\n]*(?:id_rsa|id_ed25519)[^\r\n]*\|',
        'stratum\+tcp://',
        '(?:nc|ncat)\s+-e\s+',
        '/dev/tcp/'
    )
    foreach ($p in $patterns) {
        if ($content -match "(?i)$p") { return $true }
    }
    return $false
}

# 列出可疑 hooks。跳过 *.sample。
function Get-SuspiciousHooks {
    param([Parameter(Mandatory)][string]$RepoPath)
    $result = @()
    $info = Get-HooksDirInfo -RepoPath $RepoPath
    if ($null -eq $info.Dir -or -not (Test-Path -LiteralPath $info.Dir -PathType Container)) { return ,$result }
    if ($info.IsExternal) { return ,$result }   # 仓库外 hooks：拒绝处理

    try {
        foreach ($f in (Get-ChildItem -LiteralPath $info.Dir -File -Force -ErrorAction SilentlyContinue)) {
            if ($f.Name -like '*.sample') { continue }
            if (Test-SuspiciousHook -Path $f.FullName) {
                $result += [pscustomobject]@{ Name = $f.Name; Path = $f.FullName; Length = $f.Length }
            }
        }
    } catch { }
    return $result
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    $info = Get-HooksDirInfo -RepoPath $repoPath
    if ($info.IsExternal) { return $false }    # hooksPath 指向仓库外 → 不适用（绝不越界）

    # 三处必须同时正确，否则"恒为适用"：
    #   1. Get-SuspiciousHooks 不能 `return ,$array`（空数组会被包成 1 个元素）
    #   2. 调用方不能 @(...) 直接吃返回值里的嵌套数组
    #   3. 必须显式过滤 $null（$null 在 @() 里也占 1 个位置）
    $raw = Get-SuspiciousHooks -RepoPath $repoPath
    $hooks = @()
    foreach ($h in @($raw)) {
        if ($null -eq $h) { continue }
        if ($h -is [array]) {
            foreach ($inner in $h) { if ($null -ne $inner) { $hooks += $inner } }
        } else {
            $hooks += $h
        }
    }
    return ($hooks.Count -gt 0)
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $hooks = Get-SuspiciousHooks -RepoPath $repoPath
    $items = [ordered]@{}
    foreach ($h in @($hooks)) {
        $items[[string]$h.Name] = [ordered]@{
            path   = [string]$h.Path
            sha256 = (Get-FileSha256 -Path $h.Path)
            length = [long]$h.Length
        }
    }
    return [pscustomobject]@{
        hooks      = $items
        hooksDir   = (Get-HooksDirInfo -RepoPath $repoPath).Dir
        capturedAt = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    $hooks = Get-SuspiciousHooks -RepoPath $repoPath
    if (@($hooks).Count -eq 0) { return $null }

    $names = @($hooks | ForEach-Object { $_.Name })
    return [pscustomobject]@{
        taskId   = 'QuarantineHooks'
        repo     = $repoPath
        tier     = 'T2'
        commands = @($hooks | ForEach-Object { "Move-Item '$($_.Path)' -> '<.git>/hooks-quarantine/$($_.Name)'" })
        before   = [ordered]@{ hooksDir = $Snapshot.hooksDir; hooks = $Snapshot.hooks }
        expected = "隔离 $($names.Count) 个可疑 hook：$($names -join ', ')"
        undoable = $true
        note     = '移入 .git/hooks-quarantine/，保原名与 mtime，绝不删除'
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot

    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $hooksDir = [string]$before['hooksDir']
    $quarantineSub = Join-Path $hooksDir 'hooks-quarantine'
    if (-not (Test-Path -LiteralPath $quarantineSub)) {
        try { $null = New-Item -ItemType Directory -Path $quarantineSub -Force -ErrorAction Stop }
        catch {
            return [pscustomobject]@{ state = 'failed'; after = $null; error = [ordered]@{ code = 'EACCES'; msg = "无法创建隔离目录：$($_.Exception.Message)" } }
        }
    }

    $moved = @()
    # before.hooks 的每个 value 同样是 PSCustomObject（来自 plan 文件反序列化），
    # 必须先转成字典才能继续用 ['path'] 访问，否则报"无法处理 PSObject 的属性"。
    $hooksRaw = ConvertTo-PropDictionary $before['hooks']
    $hooks = [ordered]@{}
    foreach ($hk in $hooksRaw.Keys) { $hooks[$hk] = ConvertTo-PropDictionary $hooksRaw[$hk] }
    foreach ($name in @($hooks.Keys)) {
        $src = [string]$hooks[$name]['path']
        if (-not (Test-Path -LiteralPath $src)) { continue }
        $dest = Join-Path $quarantineSub ([string]$name)
        try {
            # 保留 mtime：Move-Item 在跨卷时可能丢失，先记录后补
            $mtime = (Get-Item -LiteralPath $src -Force).LastWriteTime
            Move-Item -LiteralPath $src -Destination $dest -Force -ErrorAction Stop
            try { (Get-Item -LiteralPath $dest -Force).LastWriteTime = $mtime } catch { }
            $moved += [string]$name
        } catch {
            return [pscustomobject]@{
                state = 'failed'
                after = [ordered]@{ moved = $moved }
                error = [ordered]@{ code = 'EACCES'; msg = "移动 $name 失败：$($_.Exception.Message)" }
            }
        }
    }

    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ moved = $moved; quarantineDir = $quarantineSub }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $hooksDir = [string]$before['hooksDir']
    $quarantineSub = Join-Path $hooksDir 'hooks-quarantine'
    # before.hooks 的每个 value 同样是 PSCustomObject（来自 plan 文件反序列化），
    # 必须先转成字典才能继续用 ['path'] 访问，否则报"无法处理 PSObject 的属性"。
    $hooksRaw = ConvertTo-PropDictionary $before['hooks']
    $hooks = [ordered]@{}
    foreach ($hk in $hooksRaw.Keys) { $hooks[$hk] = ConvertTo-PropDictionary $hooksRaw[$hk] }

    $restored = @()
    $skipped = @()
    foreach ($name in @($hooks.Keys)) {
        $dest = [string]$hooks[$name]['path']
        # 幂等：原位置已存在同名文件 → 跳过（不覆盖）
        if (Test-Path -LiteralPath $dest) { $skipped += [string]$name; continue }
        $src = Join-Path $quarantineSub ([string]$name)
        if (-not (Test-Path -LiteralPath $src)) {
            return [pscustomobject]@{
                state = 'manual_required'
                manualSteps = @("隔离区找不到 $name；可手工从 $quarantineSub 恢复")
                undoResult = $null
            }
        }
        try {
            Move-Item -LiteralPath $src -Destination $dest -Force -ErrorAction Stop
            $restored += [string]$name
        } catch {
            return [pscustomobject]@{
                state = 'manual_required'
                manualSteps = @("恢复 $name 失败：$($_.Exception.Message)")
                undoResult = $null
            }
        }
    }

    if ($restored.Count -eq 0 -and $skipped.Count -gt 0) {
        return [pscustomobject]@{ state = 'noop'; manualSteps = @(); undoResult = @{ skipped = $skipped } }
    }
    return [pscustomobject]@{
        state = 'compensated'
        manualSteps = @()
        undoResult = [ordered]@{ restored = $restored; skipped = $skipped }
    }
}
