<#
.SYNOPSIS
    CleanUp.LfsFetch —— 拉取缺失的 Git LFS 对象。

.DESCRIPTION
    关联维度：D10 / D23（LFS）。Tier：T1。

    可逆性：**reversible=na** —— 纯增量下载，不删除、不改写任何本地状态，
    重复执行天然幂等（已存在的对象不会重下）。任务书 6.9 明确允许此声明。

    注意：需要网络。离线环境下 git lfs fetch 会失败，按 GIT_FAIL 处理并进入补偿
    （补偿为 noop，因为没改动任何东西）。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'LfsFetch'
        name          = '拉取缺失的 LFS 对象'
        tier          = 'T1'
        dimensions    = @('D10')
        appliesWhen   = '仓库使用 LFS 且存在未下载的 LFS 对象'
        reversible    = 'na'
        riskBefore    = 15
        riskAfter     = 5
        requiresCapabilities = @('lfs', 'not-bare')
        minGitVersion = '2.0'
        summary       = 'LFS 指针在历史里、对象却缺失，会让 checkout 得到几 KB 的指针文件而不是真实内容'
        order         = 50
    }
}

# 只读：统计缺失的 LFS 对象数
function Get-MissingLfsCount {
    param([Parameter(Mandatory)][string]$RepoPath)
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('lfs', 'fsck', '--pointers') -TimeoutSec 60
    if (-not $r.Ok) { return -1 }
    $text = [string]$r.StdOut
    # git lfs fsck 无缺失时输出 "Git LFS fsck OK" 或为空
    if ($text -match '(?i)fsck\s+OK' -or $text.Trim() -eq '') { return 0 }
    $count = 0
    foreach ($line in ($text -split "`n")) {
        if ($line.Trim() -ne '') { $count++ }
    }
    return $count
}

# 只读：仓库是否真的在用 LFS（有 .gitattributes 里的 filter=lfs 或 tracked 文件）
function Test-UsesLfs {
    param([Parameter(Mandatory)][string]$RepoPath)
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('lfs', 'ls-files', '--all') -TimeoutSec 60
    if (-not $r.Ok) { return $false }
    return (([string]$r.StdOut).Trim() -ne '')
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    if (-not (Test-UsesLfs -RepoPath $repoPath)) { return $false }
    $missing = Get-MissingLfsCount -RepoPath $repoPath
    # -1 = fsck 失败（可能是 lfs 未安装），按不适用处理，避免误报
    if ($missing -lt 0) { return $false }
    return ($missing -gt 0)
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $count = Get-MissingLfsCount -RepoPath $repoPath
    return [pscustomobject]@{
        missingCount = $count
        capturedAt   = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    if (-not (Test-CleanupApplicability -Repo $Repo)) { return $null }

    return [pscustomobject]@{
        taskId   = 'LfsFetch'
        repo     = $repoPath
        tier     = 'T1'
        commands = @('git lfs fetch --all')
        before   = [ordered]@{ missingCount = $Snapshot.missingCount }
        expected = "下载 $($Snapshot.missingCount) 个缺失的 LFS 对象"
        undoable = $false
        note     = '纯增量下载，不改写本地状态，reversible=na；undo 为 noop'
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot

    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    # --all 拉取所有 ref 引用的 LFS 对象；不指定 remote 则默认 origin
    $r = Invoke-Git -RepoPath $repoPath -Arguments @('lfs', 'fetch', '--all') -TimeoutSec 300
    if (-not $r.Ok) {
        # 网络类失败用 ETIMEDOUT 便于熔断识别
        $code = 'GIT_FAIL'
        if ([bool]$r.TimedOut) { $code = 'ETIMEDOUT' }
        elseif ($r.StdErr -match '(?i)could not|couldn''t|unable to|timed out|connection') { $code = 'ETIMEDOUT' }
        return [pscustomobject]@{
            state = 'failed'
            after = $null
            error = [ordered]@{ code = $code; msg = "lfs fetch 失败：$([string]$r.StdErr)" }
        }
    }

    $after = Get-MissingLfsCount -RepoPath $repoPath
    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ missingCount = $after }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    # reversible=na：没有需要撤销的状态变更（下载的对象留着无害，
    # 删掉反而可能影响其他仓库共享的 LFS 存储）。
    return [pscustomobject]@{
        state = 'noop'
        manualSteps = @()
        undoResult = @{ note = 'LFS 对象为纯增量下载，无需撤销' }
    }
}
