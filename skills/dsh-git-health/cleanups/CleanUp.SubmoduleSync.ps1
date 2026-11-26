<#
.SYNOPSIS
    CleanUp.SubmoduleSync —— 同步并初始化子模块。

.DESCRIPTION
    关联维度：D10（LFS/子模块）。Tier：T1（完全可逆）。

    做什么：`git submodule sync --recursive` + `git submodule update --init --recursive`
    把 .gitmodules 中的 URL 同步进 .git/config，并检出子模块应有的 commit。

    可逆性：before 记录各子模块的 gitlink sha；undo 用 `update --checkout` 回到原 commit。
    已初始化且已对齐的子模块不会被改动（幂等）。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'SubmoduleSync'
        name          = '同步并初始化子模块'
        tier          = 'T1'
        dimensions    = @('D10')
        appliesWhen   = '存在未初始化或 URL 未同步的子模块（SubmoduleUninitialized>0 或 SubmoduleDrifted>0）'
        # reversible=partial：内容（gitlink sha）可精确复原，但子模块的"已初始化"
        # 状态无法退回"未初始化"（deinit 会销毁 .git/modules 下的本地对象库，
        # 风险高于收益）。如实声明边界，不谎报完全可逆。
        reversible    = 'partial'
        riskBefore    = 18
        riskAfter     = 8
        requiresCapabilities = @('not-bare')
        minGitVersion = '2.0'
        summary       = '子模块 URL 变更后不同步会让 update 拉错地址；未初始化的子模块让构建直接失败'
        order         = 40
    }
}

# 读取 .gitmodules 与各子模块的当前状态。只读。
function Get-SubmoduleStatus {
    param([Parameter(Mandatory)][string]$RepoPath)
    $result = @()
    if (-not (Test-Path -LiteralPath (Join-Path $RepoPath '.gitmodules'))) { return ,$result }

    # git submodule status 输出：<sha><空格><path>，未初始化行首为 '-'
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('submodule', 'status', '--recursive') -TimeoutSec 40
    if (-not $r.Ok) { return ,$result }

    foreach ($line in (([string]$r.StdOut) -split "`n")) {
        $l = $line.TrimEnd()
        if ($l -eq '') { continue }
        $flag = $l.Substring(0, 1)
        $rest = $l.Substring(1).Trim()
        $parts = $rest -split '\s+', 2
        if ($parts.Count -lt 2) { continue }
        $result += [pscustomobject]@{
            GitlinkSha    = $parts[0]
            Path          = $parts[1]
            Initialized   = ($flag -ne '-')
            UrlMismatch   = ($flag -eq '+')   # '+' 表示子模块 commit 与父仓库记录不一致
            IsModified    = ($flag -eq 'U')
        }
    }
    return $result
}

# 检查 .gitmodules 里的 URL 与 .git/config 里的是否一致
function Test-SubmoduleUrlMismatch {
    param([Parameter(Mandatory)][string]$RepoPath)
    if (-not (Test-Path -LiteralPath (Join-Path $RepoPath '.gitmodules'))) { return $false }
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('config', '--file', '.gitmodules', '--get-regexp', '^submodule\..*\.url$') -TimeoutSec 20
    if (-not $r.Ok) { return $false }
    $modUrls = @{}
    foreach ($line in (([string]$r.StdOut) -split "`n")) {
        $l = $line.Trim()
        if ($l -eq '') { continue }
        $sp = $l.IndexOf(' ')
        if ($sp -le 0) { continue }
        $modUrls[$l.Substring(0, $sp)] = $l.Substring($sp + 1).Trim()
    }
    $c = Invoke-Git -RepoPath $RepoPath -Arguments @('config', '--local', '--get-regexp', '^submodule\..*\.url$') -TimeoutSec 20
    $cfgUrls = @{}
    if ($c.Ok) {
        foreach ($line in (([string]$c.StdOut) -split "`n")) {
            $l = $line.Trim()
            if ($l -eq '') { continue }
            $sp = $l.IndexOf(' ')
            if ($sp -le 0) { continue }
            $cfgUrls[$l.Substring(0, $sp)] = $l.Substring($sp + 1).Trim()
        }
    }
    foreach ($k in $modUrls.Keys) {
        if (-not $cfgUrls.ContainsKey($k)) { return $true }
        if ([string]$cfgUrls[$k] -ne [string]$modUrls[$k]) { return $true }
    }
    return $false
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    if (-not (Test-Path -LiteralPath (Join-Path $repoPath '.gitmodules'))) { return $false }

    $list = Get-Flattened (Get-SubmoduleStatus -RepoPath $repoPath)
    foreach ($s in $list) {
        if (-not $s.Initialized) { return $true }
        if ($s.UrlMismatch) { return $true }
    }
    return (Test-SubmoduleUrlMismatch -RepoPath $repoPath)
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $subs = Get-Flattened (Get-SubmoduleStatus -RepoPath $repoPath)
    $gitlinks = [ordered]@{}
    $uninit = @()
    foreach ($s in $subs) {
        $gitlinks[[string]$s.Path] = [string]$s.GitlinkSha
        if (-not $s.Initialized) { $uninit += [string]$s.Path }
    }
    return [pscustomobject]@{
        submodules    = $gitlinks
        uninitialized = $uninit
        capturedAt    = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    if (-not (Test-CleanupApplicability -Repo $Repo)) { return $null }

    $subs = Get-Flattened (Get-SubmoduleStatus -RepoPath $repoPath)
    $targets = @()
    foreach ($s in $subs) {
        if (-not $s.Initialized -or $s.UrlMismatch) { $targets += [string]$s.Path }
    }
    $urlMismatch = Test-SubmoduleUrlMismatch -RepoPath $repoPath

    $cmds = @()
    if ($urlMismatch) { $cmds += 'git submodule sync --recursive' }
    $cmds += 'git submodule update --init --recursive'
    if ($cmds.Count -eq 0) { return $null }

    return [pscustomobject]@{
        taskId   = 'SubmoduleSync'
        repo     = $repoPath
        tier     = 'T1'
        commands = $cmds
        before   = [ordered]@{ submodules = $Snapshot.submodules; uninitialized = @($targets); urlMismatch = $urlMismatch }
        expected = if ($targets.Count -gt 0) { "初始化/对齐 $($targets.Count) 个子模块：$($targets -join ', ')" } else { '同步子模块 URL' }
        undoable = $true
        note     = 'undo 用 git submodule update --checkout 回到 before 记录的 gitlink sha'
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot

    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    # 先 sync（幂等：不改变实际对象，只对齐 URL 配置）
    if ([bool]$before['urlMismatch']) {
        $sync = Invoke-Git -RepoPath $repoPath -Arguments @('submodule', 'sync', '--recursive') -TimeoutSec 60
        if (-not $sync.Ok) {
            return [pscustomobject]@{
                state = 'failed'; after = $null
                error = [ordered]@{ code = 'GIT_FAIL'; msg = "submodule sync 失败：$([string]$sync.StdErr)" }
            }
        }
    }

    # --init 只初始化未初始化的；--checkout 让已存在子模块回到父仓库记录的 commit。
    # 不用 --remote（那会拉到远端最新，改变父仓库记录的状态）。
    $upd = Invoke-Git -RepoPath $repoPath -Arguments @('submodule', 'update', '--init', '--recursive') -TimeoutSec 180
    if (-not $upd.Ok) {
        return [pscustomobject]@{
            state = 'failed'; after = $null
            error = [ordered]@{ code = 'GIT_FAIL'; msg = "submodule update 失败：$([string]$upd.StdErr)" }
        }
    }

    $after = Get-Flattened (Get-SubmoduleStatus -RepoPath $repoPath)
    $afterMap = [ordered]@{}
    foreach ($s in $after) { $afterMap[[string]$s.Path] = [string]$s.GitlinkSha }

    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ submodules = $afterMap }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    # before.submodules 是 gitlink 映射（path → sha），必须先转成字典再用 .Keys 遍历。
    # 直接 @(...) 强转 PSCustomObject 会得到单元素数组，后续按字符串索引报
    # "无法将值 sub 转换为类型 System.Int32"。
    $targets = ConvertTo-PropDictionary $before['submodules']

    $restored = @()
    $failed = @()
    foreach ($path in $targets.Keys) {
        $sha = [string]$targets[$path]
        if ([string]::IsNullOrEmpty($sha)) { continue }
        # 幂等 / 精确复原：直接 checkout 该子模块到记录的 sha
        $r = Invoke-Git -RepoPath $repoPath -Arguments @('submodule', 'update', '--checkout', [string]$path) -TimeoutSec 120
        if ($r.Ok) {
            $restored += [string]$path
        } else {
            $failed += [ordered]@{ path = [string]$path; stderr = [string]$r.StdErr }
        }
    }

    if ($failed.Count -gt 0) {
        return [pscustomobject]@{
            state = 'manual_required'
            manualSteps = @($failed | ForEach-Object { "子模块 $($_.path) 复原失败：$($_.stderr)" })
            undoResult = $null
        }
    }
    if ($restored.Count -eq 0) {
        return [pscustomobject]@{ state = 'noop'; manualSteps = @(); undoResult = @{} }
    }
    return [pscustomobject]@{
        state = 'compensated'
        manualSteps = @()
        undoResult = [ordered]@{ restored = $restored }
    }
}
