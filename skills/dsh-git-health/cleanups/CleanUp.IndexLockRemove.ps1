<#
.SYNOPSIS
    CleanUp.IndexLockRemove —— 清除陈旧 .git/index.lock。

.DESCRIPTION
    关联维度：D24（index.lock 残留）。Tier：T2（需快照兜底）。

    双保险（任务书 6.9 明确的"验龄"要求）：
      1. 龄期门槛：锁文件 mtime 距今不足 -MinIndexLockAgeMin（默认 60 分钟）→ 拒绝执行。
         刚创建的锁通常是 git 正在运行的标志，删掉会损坏并发操作。
      2. 隔离区：锁文件先复制进隔离区并记 sha256，再从原位置移除。

    注意：本组件不删除锁文件内容 —— 它先入隔离区。undo 把隔离区副本复制回原路径。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'IndexLockRemove'
        name          = '清除陈旧 index.lock'
        tier          = 'T2'
        dimensions    = @('D24')
        appliesWhen   = '存在 .git/index.lock 且龄期超过 MinIndexLockAgeMin'
        reversible    = 'yes'
        riskBefore    = 25
        riskAfter     = 10
        requiresCapabilities = @('not-bare')
        minGitVersion = '2.0'
        summary       = '残留 index.lock 会让后续所有 git 操作报 "index.lock exists"，是"仓库突然不能用了"的最常见原因'
        order         = 60
    }
}

# 定位锁文件与其龄期（分钟）。返回 { Path; Exists; AgeMinutes }。
function Get-IndexLockInfo {
    param([Parameter(Mandatory)][string]$RepoPath)
    $info = [pscustomobject]@{ Path = $null; Exists = $false; AgeMinutes = 0.0; Specified = $null }
    $gitDir = Join-Path $RepoPath '.git'
    if (-not (Test-Path -LiteralPath $gitDir -PathType Container)) {
        # .git 文件（worktree/submodule）：读 gitdir: 指针
        if (Test-Path -LiteralPath $gitDir -PathType Leaf) {
            try {
                $first = Get-Content -LiteralPath $gitDir -TotalCount 1 -ErrorAction Stop
                if ($first -match '^gitdir:\s*(.+)$') {
                    $ptr = $Matches[1].Trim()
                    if ([System.IO.Path]::IsPathRooted($ptr)) { $gitDir = $ptr }
                    else { $gitDir = [System.IO.Path]::GetFullPath((Join-Path $RepoPath $ptr)) }
                }
            } catch { }
        } else {
            return $info
        }
    }
    $lockPath = Join-Path $gitDir 'index.lock'
    $info.Path = $lockPath
    if (-not (Test-Path -LiteralPath $lockPath)) { return $info }
    $info.Exists = $true
    try {
        $fi = Get-Item -LiteralPath $lockPath -Force -ErrorAction Stop
        $info.AgeMinutes = ((Get-Date) - $fi.LastWriteTime).TotalMinutes
    } catch { $info.AgeMinutes = 0.0 }
    return $info
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    $info = Get-IndexLockInfo -RepoPath $repoPath
    return [bool]$info.Exists
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $info = Get-IndexLockInfo -RepoPath $repoPath
    $sha = $null
    $bytes = $null
    if ($info.Exists -and $info.Path) {
        $sha = Get-FileSha256 -Path $info.Path
        try { $bytes = (Get-Item -LiteralPath $info.Path).Length } catch { }
    }
    return [pscustomobject]@{
        lockPath   = $info.Path
        exists     = [bool]$info.Exists
        ageMinutes = [Math]::Round([double]$info.AgeMinutes, 1)
        sha256     = $sha
        bytes      = $bytes
        capturedAt = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    $info = Get-IndexLockInfo -RepoPath $repoPath
    if (-not $info.Exists) { return $null }

    $age = [Math]::Round([double]$info.AgeMinutes, 1)
    $minAge = [int]$Script:OrchestratorConfig['MinIndexLockAgeMin']
    $tooYoung = ($age -lt $minAge)

    return [pscustomobject]@{
        taskId   = 'IndexLockRemove'
        repo     = $repoPath
        tier     = 'T2'
        commands = @("MoveToQuarantine '$($info.Path)'", "Remove-Item '$($info.Path)'")
        before   = [ordered]@{
            lockPath   = $info.Path
            ageMinutes = $age
            sha256     = $Snapshot.sha256
            bytes      = $Snapshot.bytes
        }
        expected = "锁文件龄期 $age 分钟（门槛 $minAge 分钟），移入隔离区后移除"
        undoable = $true
        note     = if ($tooYoung) { "龄期不足 $minAge 分钟，执行时会拒绝（skipped_locked）" } else { '锁文件先入隔离区并记 sha256' }
        refuseReason = if ($tooYoung) { "龄期 $age 分钟 < 门槛 $minAge 分钟" } else { $null }
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $info = Get-IndexLockInfo -RepoPath $repoPath
    if (-not $info.Exists) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    # 龄期门槛是硬门禁：不足则拒绝，不改动任何东西
    $age = [double]$info.AgeMinutes
    $minAge = [int]$Script:OrchestratorConfig['MinIndexLockAgeMin']
    if ($age -lt $minAge) {
        return [pscustomobject]@{
            state = 'skipped_locked'
            after = [ordered]@{ ageMinutes = [Math]::Round($age, 1) }
            error = $null
        }
    }

    # 先入隔离区（不直接删）
    $quarantineDir = [string]$Script:CurrentQuarantineDir
    $mv = Move-ToQuarantine -SourcePath $info.Path -QuarantineDir $quarantineDir `
        -Repo $repoPath -ActionId ([string](Get-PropValue -Object $Action -Name 'actionId')) -TaskId 'IndexLockRemove' `
        -RetentionDays ([int]$Script:OrchestratorConfig['RetentionDays'])
    if (-not $mv.Ok) {
        return [pscustomobject]@{
            state = 'failed'
            after = $null
            error = [ordered]@{ code = 'EACCES'; msg = "移入隔离区失败：$($mv.Error)" }
        }
    }

    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ quarantinedAs = $mv.QuarantinedPath; sha256 = $mv.Sha256 }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $lockPath = [string]$before['lockPath']

    # 幂等：锁文件已存在 → noop
    if (Test-Path -LiteralPath $lockPath) {
        return [pscustomobject]@{ state = 'noop'; manualSteps = @(); undoResult = @{ lockPath = $lockPath } }
    }

    # 从隔离区找回：按 actionId 前缀在 manifest 里查
    $quarantineDir = [string]$Script:CurrentQuarantineDir
    $manifestPath = Join-Path $quarantineDir 'manifest.json'
    $found = $null
    if (Test-Path -LiteralPath $manifestPath) {
        try {
            $doc = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $aid = [string](Get-PropValue -Object $Action -Name 'actionId')
            foreach ($it in @($doc.items)) {
                if ([string]$it.actionId -eq $aid -and [string]$it.originalPath -eq $lockPath) { $found = $it; break }
            }
        } catch { }
    }
    if ($null -eq $found) {
        return [pscustomobject]@{
            state = 'manual_required'
            manualSteps = @("隔离区找不到 $lockPath 的副本；可手工执行：git update-index --refresh")
            undoResult = $null
        }
    }

    $src = Join-Path $quarantineDir ([string]$found.quarantinedAs)
    $restore = Restore-FromQuarantine -QuarantinedPath $src -OriginalPath $lockPath
    if ($restore.Ok) {
        return [pscustomobject]@{ state = 'compensated'; manualSteps = @(); undoResult = [ordered]@{ restored = $lockPath } }
    }
    return [pscustomobject]@{
        state = 'manual_required'
        manualSteps = @("还原 $lockPath 失败：$($restore.Error)")
        undoResult = $null
    }
}
