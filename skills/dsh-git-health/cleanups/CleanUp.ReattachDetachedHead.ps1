<#
.SYNOPSIS
    CleanUp.ReattachDetachedHead —— 游离 HEAD 切回默认分支。

.DESCRIPTION
    关联维度：D11（游离 HEAD）。Tier：T1（完全可逆）。

    可逆性：before 记录原 HEAD sha，undo 用 `git switch --detach <sha>` 回到游离态，
    与原状态完全一致（用户不会因为"被切走"而丢失任何提交）。

    注意：切换分支前必须确认工作区干净。有未提交改动时**不做切换**——
    切换会把改动带过去或冲突，属于"修改用户工作区"（红线 5）。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'ReattachDetachedHead'
        name          = '游离 HEAD 切回分支'
        tier          = 'T1'
        dimensions    = @('D11')
        appliesWhen   = 'HEAD 处于游离状态（Detached=true）且工作区干净'
        reversible    = 'yes'
        riskBefore    = 15
        riskAfter     = 8
        requiresCapabilities = @('not-bare', 'not-in-rebase')
        minGitVersion = '2.0'
        summary       = '游离 HEAD 下新提交不属于任何分支，极易在切走后成为不可达对象而丢失'
        order         = 30
    }
}



function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    if (-not (Test-DetachedHead -RepoPath $repoPath)) { return $false }
    # 有未提交改动时不适用：切换会动用户工作区
    if (-not (Test-CleanWorktree -RepoPath $repoPath)) { return $false }
    # 目标分支必须存在
    $def = Get-DefaultBranchName -RepoPath $repoPath
    if ([string]::IsNullOrEmpty($def)) { return $false }
    return $true
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $sha = ''
    $r = Invoke-Git -RepoPath $repoPath -Arguments @('rev-parse', 'HEAD') -TimeoutSec 15
    if ($r.Ok) { $sha = ([string]$r.StdOut).Trim() }
    return [pscustomobject]@{
        headSha       = $sha
        detached      = $true
        defaultBranch = (Get-DefaultBranchName -RepoPath $repoPath)
        capturedAt    = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    if (-not (Test-CleanupApplicability -Repo $Repo)) { return $null }

    $sha = [string]$Snapshot.headSha
    $def = [string]$Snapshot.defaultBranch
    if ([string]::IsNullOrEmpty($sha) -or [string]::IsNullOrEmpty($def)) { return $null }

    return [pscustomobject]@{
        taskId   = 'ReattachDetachedHead'
        repo     = $repoPath
        tier     = 'T1'
        commands = @("git switch $def")
        before   = [ordered]@{ headSha = $sha; detached = $true }
        expected = "HEAD 从游离态($sha) 切回分支 $def"
        undoable = $true
        note     = "undo 用 git switch --detach $sha 回到原游离状态"
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot

    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $sha = [string]$before['headSha']
    $def = Get-DefaultBranchName -RepoPath $repoPath
    if ([string]::IsNullOrEmpty($def)) {
        return [pscustomobject]@{ state = 'failed'; after = $null; error = [ordered]@{ code = 'GIT_FAIL'; msg = '找不到默认分支' } }
    }

    # 用 switch 而非 checkout：switch 语义更明确（只切分支，不会误动文件）。
    # 带 -f 会覆盖工作区 —— 绝不用；工作区已在 Applicability 里确认干净。
    $r = Invoke-Git -RepoPath $repoPath -Arguments @('switch', $def) -TimeoutSec 30
    if (-not $r.Ok) {
        return [pscustomobject]@{
            state = 'failed'
            after = @{ headSha = $sha }
            error = [ordered]@{ code = 'GIT_FAIL'; msg = "switch $def 失败：$([string]$r.StdErr)" }
        }
    }
    $newSha = ''
    $h = Invoke-Git -RepoPath $repoPath -Arguments @('rev-parse', 'HEAD') -TimeoutSec 15
    if ($h.Ok) { $newSha = ([string]$h.StdOut).Trim() }

    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ headSha = $newSha; branch = $def }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $sha = [string]$before['headSha']
    if ([string]::IsNullOrEmpty($sha)) {
        return [pscustomobject]@{ state = 'manual_required'; manualSteps = @('before 快照缺少 headSha'); undoResult = $null }
    }

    # 幂等：已经处于该 sha 的游离态 → noop
    if (Test-DetachedHead -RepoPath $repoPath) {
        $cur = Invoke-Git -RepoPath $repoPath -Arguments @('rev-parse', 'HEAD') -TimeoutSec 15
        if ($cur.Ok -and ([string]$cur.StdOut).Trim() -eq $sha) {
            return [pscustomobject]@{ state = 'noop'; manualSteps = @(); undoResult = @{ headSha = $sha } }
        }
    }

    # 回到原游离状态。工作区不干净时不强行切换（不覆盖用户改动）
    if (-not (Test-CleanWorktree -RepoPath $repoPath)) {
        return [pscustomobject]@{
            state = 'manual_required'
            manualSteps = @("工作区有未提交改动，未自动切回游离态；可手工执行：git switch --detach $sha")
            undoResult = $null
        }
    }

    $r = Invoke-Git -RepoPath $repoPath -Arguments @('switch', '--detach', $sha) -TimeoutSec 30
    if ($r.Ok) {
        return [pscustomobject]@{ state = 'compensated'; manualSteps = @(); undoResult = [ordered]@{ headSha = $sha; detached = $true } }
    }
    return [pscustomobject]@{
        state = 'manual_required'
        manualSteps = @("切回游离态失败：$([string]$r.StdErr)", "可手工执行：git switch --detach $sha")
        undoResult = $null
    }
}
