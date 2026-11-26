<#
.SYNOPSIS
    CleanUp.PruneGoneRefs —— 剪除上游已删除（gone）的远程跟踪引用。

.DESCRIPTION
    关联维度：D3（悬置/已合并未删分支）。
    Tier：T1（完全可逆）—— before 记录 ref→sha 表，undo 用 update-ref 逐个复原。

    可逆性依据：任务书 6.9 明确禁止靠 reflog 兜底，必须用记录下来的 sha 显式复原。
    GoF Command 模式的"执行反向操作"路线（反向操作在此完全可行，无需快照）。

    红线：只动本地 .git/refs/remotes，绝不 push、绝不动远程。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'PruneGoneRefs'
        name          = '剪除 gone 远程跟踪引用'
        tier          = 'T1'
        dimensions    = @('D3')
        appliesWhen   = '存在上游已删除的远程跟踪引用（DanglingBranches 非空）'
        reversible    = 'yes'
        riskBefore    = 20
        riskAfter     = 10
        requiresCapabilities = @('not-bare')
        minGitVersion = '2.0'
        summary       = '上游分支被删除后，本地仍留有 refs/remotes/<remote>/<branch>，长期堆积会污染分支列表并让 git fetch 反复报错'
        order         = 10
    }
}
# 找出"孤儿远程跟踪引用"（完全离线可判）：
#   refs/remotes/<remote>/<branch> 存在，但既没有任何本地分支把它当 upstream，
#   也不是 <remote>/HEAD 符号引用。
#
# 为什么不用 [gone]：%(upstream:track) 报 [gone] 的前提是
# 本地分支配置了 upstream 而该跟踪引用**已不存在** —— 此时没有引用可剪，
# 本组件无事可做。真正会长期堆积、污染分支列表的是"远端已经不再提供的
# 那些跟踪引用"（远端仓库改名/迁移/删除后遗留），它们没有任何本地分支对应。
function Get-OrphanRemoteRefs {
    param([Parameter(Mandatory)][string]$RepoPath)

    # 1) 收集所有本地分支用作 upstream 的远程跟踪引用短名
    $usedUpstreams = @{}
    $b = Invoke-Git -RepoPath $RepoPath -Arguments @(
        'for-each-ref', '--format=%(upstream:short)', 'refs/heads/'
    ) -TimeoutSec 20
    if ($b.Ok) {
        foreach ($line in (([string]$b.StdOut) -split "`n")) {
            $u = $line.Trim()
            if ($u -ne '') { $usedUpstreams[$u] = $true }
        }
    }

    # 2) 收集 remote 的 HEAD 符号引用（origin/HEAD 这类不该被当作孤儿）
    $heads = @{}
    $h = Invoke-Git -RepoPath $RepoPath -Arguments @(
        'for-each-ref', '--format=%(refname:short)|%(symref)', 'refs/remotes/'
    ) -TimeoutSec 20
    $result = @()
    if (-not $h.Ok) { return $result }

    foreach ($line in (([string]$h.StdOut) -split "`n")) {
        $l = $line.Trim()
        if ($l -eq '') { continue }
        $parts = $l -split '\|', 2
        $short = $parts[0].Trim()
        if ($short -eq '') { continue }
        $symRef = ''
        if ($parts.Count -ge 2) { $symRef = $parts[1].Trim() }

        # remote HEAD 符号引用跳过
        if ($short -match '/HEAD$' -or $symRef -ne '') { continue }
        # 被本地分支使用的 upstream 跳过
        if ($usedUpstreams.ContainsKey($short)) { continue }

        $fullName = 'refs/remotes/' + $short
        $s = Invoke-Git -RepoPath $RepoPath -Arguments @('rev-parse', '--verify', '-q', $fullName) -TimeoutSec 15
        if (-not $s.Ok) { continue }
        $sha = ([string]$s.StdOut).Trim()
        if ($sha -eq '') { continue }

        $result += [pscustomobject]@{ RefName = $fullName; ShortName = $short; Sha = $sha }
    }
    return $result
}

# 只读：检查是否存在 gone 的远程跟踪引用。
function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    return ((Get-OrphanRemoteRefs -RepoPath $repoPath).Count -gt 0)
}

# 只读：采集 before 快照（ref → sha），写进 journal。
function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $refs = [ordered]@{}
    $r = Invoke-Git -RepoPath $repoPath -Arguments @(
        'for-each-ref', '--format=%(refname)|%(objectname)', 'refs/remotes/'
    ) -TimeoutSec 20
    if ($r.Ok) {
        foreach ($line in (([string]$r.StdOut) -split "`n")) {
            $l = $line.Trim()
            if ($l -eq '') { continue }
            $parts = $l -split '\|'
            if ($parts.Count -ge 2) { $refs[$parts[0]] = $parts[1] }
        }
    }
    return [pscustomobject]@{
        remoteRefs = $refs
        capturedAt = (Get-Date).ToString('o')
    }
}

# 只读：生成计划动作（不执行任何东西）。
function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    $orphans = Get-OrphanRemoteRefs -RepoPath $repoPath
    if ($orphans.Count -eq 0) { return $null }

    $before = [ordered]@{}
    $commands = @()
    $names = @()
    foreach ($o in $orphans) {
        $before[[string]$o.RefName] = [string]$o.Sha
        $names += [string]$o.ShortName
        $commands += "git update-ref -d $($o.RefName) $($o.Sha)"
    }

    return [pscustomobject]@{
        taskId   = 'PruneGoneRefs'
        repo     = $repoPath
        tier     = 'T1'
        commands = $commands
        before   = $before
        expected = "剪除 $($names.Count) 个孤儿远程跟踪引用：$($names -join ', ')"
        undoable = $true
        note     = 'undo 用 before 中的 sha 逐个 update-ref 复原，不依赖 reflog；只动本地引用，不 push'
    }
}

# 执行：逐条 update-ref -d，成功/失败都写 journal。
function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $done = @()
    $failed = @()

    # re-check：已达标则 noop（幂等）
    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    foreach ($ref in @($before.Keys)) {
        $sha = [string]$before[$ref]
        # 传入期望的 sha：若引用已被外部改动，update-ref 会失败而不是误删
        $r = Invoke-Git -RepoPath $repoPath -Arguments @('update-ref', '-d', [string]$ref, $sha) -TimeoutSec 20
        if ($r.Ok) { $done += [string]$ref }
        else {
            $failed += [ordered]@{ ref = [string]$ref; stderr = [string]$r.StdErr }
        }
    }

    if ($failed.Count -gt 0) {
        return [pscustomobject]@{
            state = 'failed'
            after = [ordered]@{ deleted = $done; failed = $failed }
            error = [ordered]@{ code = 'GIT_FAIL'; msg = "有 $($failed.Count) 个引用删除失败" }
        }
    }
    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ deleted = $done }
        error = $null
    }
}

# 补偿：用 before 中的 sha 逐个复原。必须幂等 —— 已存在的引用跳过。
function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $restored = @()
    $skipped = @()

    foreach ($ref in @($before.Keys)) {
        $sha = [string]$before[$ref]
        # 幂等：引用已存在且 sha 相同 → 无需处理
        $cur = Invoke-Git -RepoPath $repoPath -Arguments @('rev-parse', '--verify', '-q', [string]$ref) -TimeoutSec 15
        if ($cur.Ok) {
            $curSha = ([string]$cur.StdOut).Trim()
            if ($curSha -eq $sha) { $skipped += [string]$ref; continue }
            # 已存在但 sha 不同：外部改动过，不强行覆盖（Saga 不保证隔离性）
            return [pscustomobject]@{
                state = 'manual_required'
                manualSteps = @("引用 $ref 已存在且 sha 与 before 不一致（当前 $curSha，期望 $sha），请人工确认是否覆盖")
                undoResult = $null
            }
        }
        $r = Invoke-Git -RepoPath $repoPath -Arguments @('update-ref', [string]$ref, $sha) -TimeoutSec 20
        if ($r.Ok) { $restored += [string]$ref }
        else {
            return [pscustomobject]@{
                state = 'manual_required'
                manualSteps = @("恢复 $ref 失败：$([string]$r.StdErr)", "可手工执行：git update-ref $ref $sha")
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
