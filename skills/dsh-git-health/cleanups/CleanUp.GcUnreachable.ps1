<#
.SYNOPSIS
    CleanUp.GcUnreachable —— 回收不可达对象（T3，不可逆）。

.DESCRIPTION
    关联维度：D5（对象库完整性/体积）、D15（reflog/gc）。Tier：**T3 不可逆**。

    强制前置条件（任务书 6.9，缺一即拒绝执行）：
      1. 先 `git bundle create` 做**全量镜像**进隔离区；
      2. `git bundle verify` 必须通过；
      3. 两步任一失败 → **拒绝执行 gc**，返回 skipped_capability，不改动任何东西。

    不可逆性：gc --prune=now 删掉的对象无法从 reflog 恢复。补偿只能给出
    "从 bundle 重建"的人工指引，不假装能自动回滚。

    门禁：编排器要求 -Tier All + -ConfirmTier3 + -HumanPassphrase "I_UNDERSTAND"，
    否则本组件的动作在计划阶段就被 rejected。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'GcUnreachable'
        name          = '回收不可达对象（危险）'
        tier          = 'T3'
        dimensions    = @('D5', 'D15')
        appliesWhen   = '对象库中存在大量可 prune 的不可达对象，且回收收益显著'
        reversible    = 'no'
        riskBefore    = 10
        riskAfter     = 5
        requiresCapabilities = @('not-in-rebase')
        minGitVersion = '2.15'
        summary       = '删除不可达对象可显著缩小仓库，但**不可恢复** —— 必须先全量 bundle 镜像才允许执行'
        order         = 100
    }
}

# 只读：可 prune 的对象数（prune --dry-run 不删除）
function Get-PruneCandidateCount {
    param([Parameter(Mandatory)][string]$RepoPath)
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('prune', '--dry-run', '--expire=now') -TimeoutSec 120
    if (-not $r.Ok) { return -1 }
    $n = 0
    foreach ($line in (([string]$r.StdOut) -split "`n")) {
        if ($line.Trim() -ne '' -and $line -match '^(remove|would remove|\*)') { $n++ }
    }
    if ($n -eq 0) {
        # 不同 git 版本输出格式不同：统计非空行兜底
        foreach ($line in (([string]$r.StdOut) -split "`n")) {
            if ($line.Trim() -ne '') { $n++ }
        }
    }
    return $n
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    # 阈值：至少 100 个可 prune 对象才值得冒险（避免为几个对象做不可逆操作）
    $n = Get-PruneCandidateCount -RepoPath $repoPath
    return ($n -ge 100)
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $n = Get-PruneCandidateCount -RepoPath $repoPath
    $headSha = ''
    $h = Invoke-Git -RepoPath $repoPath -Arguments @('rev-parse', 'HEAD') -TimeoutSec 15
    if ($h.Ok) { $headSha = ([string]$h.StdOut).Trim() }
    return [pscustomobject]@{
        prunableCount = $n
        headSha       = $headSha
        capturedAt    = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    if (-not (Test-CleanupApplicability -Repo $Repo)) { return $null }

    return [pscustomobject]@{
        taskId   = 'GcUnreachable'
        repo     = $repoPath
        tier     = 'T3'
        commands = @(
            'git bundle create <quarantine>/mirror.bundle --all',
            'git bundle verify <quarantine>/mirror.bundle',
            'git gc --prune=now'
        )
        before   = [ordered]@{ prunableCount = $Snapshot.prunableCount; headSha = $Snapshot.headSha }
        expected = "回收 $($Snapshot.prunableCount) 个不可达对象（先全量 bundle，校验通过才执行）"
        undoable = $false
        note     = 'T3 不可逆：必须先 bundle + verify，任一步失败即拒绝执行；undo 仅提供人工重建指引'
        requiresHuman = $true
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot

    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    $quarantineDir = [string]$Script:CurrentQuarantineDir
    $actionId = [string](Get-PropValue -Object $Action -Name 'actionId')
    $bundlePath = Join-Path $quarantineDir "mirror-$actionId.bundle"

    # ---- 硬前置 1：全量 bundle 镜像 ----
    $b = Invoke-Git -RepoPath $repoPath -Arguments @('bundle', 'create', $bundlePath, '--all') -TimeoutSec 600
    if (-not $b.Ok) {
        return [pscustomobject]@{
            state = 'skipped_capability'
            after = $null
            error = [ordered]@{ code = 'CAPABILITY'; msg = "全量 bundle 失败，拒绝执行 gc（安全优先）：$([string]$b.StdErr)" }
        }
    }

    # ---- 硬前置 2：bundle 必须可验证 ----
    $v = Invoke-Git -RepoPath $repoPath -Arguments @('bundle', 'verify', $bundlePath) -TimeoutSec 300
    if (-not $v.Ok) {
        return [pscustomobject]@{
            state = 'skipped_capability'
            after = $null
            error = [ordered]@{ code = 'CAPABILITY'; msg = "bundle verify 未通过，拒绝执行 gc：$([string]$v.StdErr)" }
        }
    }

    # ---- 两步都过了才允许 gc ----
    $g = Invoke-Git -RepoPath $repoPath -Arguments @('gc', '--prune=now') -TimeoutSec 900
    if (-not $g.Ok) {
        return [pscustomobject]@{
            state = 'failed'
            after = [ordered]@{ bundle = $bundlePath }
            error = [ordered]@{ code = 'GIT_FAIL'; msg = "gc 失败：$([string]$g.StdErr)" }
        }
    }

    $afterN = Get-PruneCandidateCount -RepoPath $repoPath
    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ prunableCount = $afterN; bundle = $bundlePath; bundleVerified = $true }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    # T3 不可逆：不做任何自动补偿（那会给人虚假安全感），只给出可执行的人工重建指引。
    $quarantineDir = [string]$Script:CurrentQuarantineDir
    $actionId = [string](Get-PropValue -Object $Action -Name 'actionId')
    $bundlePath = Join-Path $quarantineDir "mirror-$actionId.bundle"
    $repoPath = [string]$Repo.RepoRoot

    $steps = @(
        "T3 动作不可自动回滚（gc --prune=now 已物理删除对象）。",
        "已回收前的全量镜像位于：$bundlePath",
        "如需重建，可在新目录执行：",
        "  git clone '$bundlePath' '<新路径>'",
        "  # 或只校验镜像完整性：git bundle verify '$bundlePath'",
        "原仓库路径：$repoPath（当前状态保持不变，未做任何进一步修改）"
    )
    return [pscustomobject]@{
        state = 'manual_required'
        manualSteps = $steps
        undoResult = $null
    }
}
