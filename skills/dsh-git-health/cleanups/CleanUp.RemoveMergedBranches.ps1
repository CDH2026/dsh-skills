<#
.SYNOPSIS
    CleanUp.RemoveMergedBranches —— 删除已合并进默认分支的本地分支。

.DESCRIPTION
    关联维度：D3（悬置/已合并未删分支）。Tier：T1（完全可逆）。

    安全边界（任务书 6.9）：
      * 只删**已合并进默认分支**且**非默认分支本身**的本地分支；
      * 绝不删未合并分支，绝不 `branch -D`；
      * 被 worktree 占用的分支不可删（跳过并记录）。

    可逆性：before 记录 branch→sha，undo 用 `git branch <name> <sha>` 重建。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'RemoveMergedBranches'
        name          = '删除已合并的本地分支'
        tier          = 'T1'
        dimensions    = @('D3')
        appliesWhen   = '存在已合并进默认分支但未删除的本地分支（MergedButNotDeleted 非空）'
        reversible    = 'yes'
        riskBefore    = 15
        riskAfter     = 8
        requiresCapabilities = @('not-bare', 'not-in-rebase')
        minGitVersion = '2.0'
        summary       = '已合并分支长期堆积会让分支列表失真，也让"DanglingBranches"这类判断失去信噪比'
        order         = 20
    }
}


# 找出所有"已合并进默认分支且非默认分支"的本地分支。
function Get-MergedBranchList {
    param([Parameter(Mandatory)][string]$RepoPath)
    $result = @()
    $def = Get-DefaultBranchName -RepoPath $RepoPath
    if ([string]::IsNullOrEmpty($def)) { return ,$result }

    # 用 for-each-ref 而不是 git branch --merged：
    # 后者在游离 HEAD 下会额外输出伪引用 "(HEAD detached at <sha>)"，
    # 它不等于任何真实分支名，会被误当成"可删除的已合并分支"。
    # for-each-ref 只遍历 refs/heads 下的真实引用，不产生 HEAD 伪条目。
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @(
        'for-each-ref', "--merged=$def", '--format=%(refname:short)|%(objectname)', 'refs/heads/'
    ) -TimeoutSec 25
    if (-not $r.Ok) { return ,$result }

    # 被 worktree 占用的分支不可删
    $busy = @{}
    $w = Invoke-Git -RepoPath $RepoPath -Arguments @('worktree', 'list', '--porcelain') -TimeoutSec 15
    if ($w.Ok) {
        foreach ($line in (([string]$w.StdOut) -split "`n")) {
            $l = $line.Trim()
            if ($l -match '^branch refs/heads/(.+)$') { $busy[$Matches[1]] = $true }
        }
    }

    foreach ($line in (([string]$r.StdOut) -split "`n")) {
        $l = $line.Trim()
        if ($l -eq '') { continue }
        $parts = $l -split '\|'
        if ($parts.Count -lt 2) { continue }
        $name = $parts[0]
        $sha = $parts[1]
        if ($name -eq $def) { continue }
        if ($busy.ContainsKey($name)) { continue }
        $result += [pscustomobject]@{ Name = $name; Sha = $sha }
    }
    return $result
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    $list = Get-Flattened (Get-MergedBranchList -RepoPath $repoPath)
    return ($list.Count -gt 0)
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $branches = [ordered]@{}
    $list = Get-Flattened (Get-MergedBranchList -RepoPath $repoPath)
    foreach ($b in $list) { $branches[$b.Name] = $b.Sha }
    return [pscustomobject]@{
        mergedBranches = $branches
        defaultBranch  = (Get-DefaultBranchName -RepoPath $repoPath)
        capturedAt     = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    $list = Get-Flattened (Get-MergedBranchList -RepoPath $repoPath)
    if ($list.Count -eq 0) { return $null }

    $before = [ordered]@{}
    $commands = @()
    $names = @()
    foreach ($b in $list) {
        $before[$b.Name] = $b.Sha
        $names += $b.Name
        # 用 -d（安全删除），已合并才会成功；绝不用 -D
        $commands += "git branch -d $($b.Name)"
    }

    return [pscustomobject]@{
        taskId   = 'RemoveMergedBranches'
        repo     = $repoPath
        tier     = 'T1'
        commands = $commands
        before   = $before
        expected = "删除 $($names.Count) 个已合并分支：$($names -join ', ')"
        undoable = $true
        note     = "仅删已合并进默认分支的分支；undo 用 git branch <name> <sha> 重建"
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')

    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    $deleted = @()
    $failed = @()
    foreach ($name in @($before.Keys)) {
        # 关键：用 -d 而非 -D。未合并分支会在这里被 git 自己拒绝，形成第二道保险。
        $r = Invoke-Git -RepoPath $repoPath -Arguments @('branch', '-d', [string]$name) -TimeoutSec 20
        if ($r.Ok) { $deleted += [string]$name }
        else {
            $failed += [ordered]@{ branch = [string]$name; stderr = [string]$r.StdErr }
        }
    }

    # 部分失败：已删的仍算 applied（undo 可复原），但整体报 failed 以触发补偿
    if ($failed.Count -gt 0) {
        return [pscustomobject]@{
            state = 'failed'
            after = [ordered]@{ deleted = $deleted; failed = $failed }
            error = [ordered]@{ code = 'GIT_FAIL'; msg = "有 $($failed.Count) 个分支删除失败（多因未合并被 git 拒绝）" }
        }
    }
    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ deleted = $deleted }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $restored = @()
    $skipped = @()

    foreach ($name in @($before.Keys)) {
        $sha = [string]$before[$name]
        # 幂等：分支已存在 → 跳过（不覆盖）
        $cur = Invoke-Git -RepoPath $repoPath -Arguments @('show-ref', '--verify', '--quiet', "refs/heads/$name") -TimeoutSec 15
        if ($cur.Ok -and $cur.ExitCode -eq 0) { $skipped += [string]$name; continue }

        $r = Invoke-Git -RepoPath $repoPath -Arguments @('branch', [string]$name, $sha) -TimeoutSec 20
        if ($r.Ok) { $restored += [string]$name }
        else {
            return [pscustomobject]@{
                state = 'manual_required'
                manualSteps = @("重建分支 $name 失败：$([string]$r.StdErr)", "可手工执行：git branch $name $sha")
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
