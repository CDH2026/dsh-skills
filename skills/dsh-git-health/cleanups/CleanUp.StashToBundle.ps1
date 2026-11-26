<#
.SYNOPSIS
    CleanUp.StashToBundle —— 把 stash 内容导出为可长期保存的 patch + ref 快照。

.DESCRIPTION
    关联维度：D2（脏工作区/Stash）。Tier：T2（需快照兜底）。

    与"删 stash"的区别：本组件**不删 stash**，只把 stash 内容导出成：
      * 隔离区里的 `stash-<n>.patch`（可 git apply 复原）
      * 一个包装 ref（refs/health-archive/stash-<n>），防止 stash 被后续
        `git stash drop` 或 gc 意外清掉

    这是"给用户兜底"的动作，不是"清理用户数据"。风险声明：
      reversible=yes —— 产生的 ref 与 patch 都能精确对应回原 stash commit。

    注意：stash 堆积（StashCount 大）时，最有价值的是**留存证据**而不是删掉。
    真正删除 stash 属 T3，本组件不做。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'StashToBundle'
        name          = 'stash 归档为 patch + 保护 ref'
        tier          = 'T2'
        dimensions    = @('D2')
        appliesWhen   = '存在 stash 且尚未归档（StashCount>0）'
        reversible    = 'yes'
        riskBefore    = 12
        riskAfter     = 4
        requiresCapabilities = @('not-bare')
        minGitVersion = '2.0'
        summary       = 'stash 只在 reflog 里，gc/reflog expire 后可能永久丢失；归档成 patch 与 ref 才真正安全'
        order         = 80
    }
}

# 列出 stash（只读）。返回 [{ Index; Sha; Message }]
function Get-StashList {
    param([Parameter(Mandatory)][string]$RepoPath)
    $result = @()
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('stash', 'list', '--format=%gd|%H|%gs') -TimeoutSec 30
    if (-not $r.Ok) { return ,$result }
    $i = 0
    foreach ($line in (([string]$r.StdOut) -split "`n")) {
        $l = $line.Trim()
        if ($l -eq '') { continue }
        $parts = $l -split '\|', 3
        if ($parts.Count -lt 2) { continue }
        $result += [pscustomobject]@{
            Index   = $i
            Ref     = $parts[0]
            Sha     = $parts[1]
            Message = if ($parts.Count -ge 3) { $parts[2] } else { '' }
        }
        $i++
    }
    return $result
}

# 已归档的 ref 列表（refs/health-archive/stash-*）
function Get-ArchivedStashRefs {
    param([Parameter(Mandatory)][string]$RepoPath)
    $map = @{}
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('for-each-ref', '--format=%(refname)|%(objectname)', 'refs/health-archive/') -TimeoutSec 20
    if ($r.Ok) {
        foreach ($line in (([string]$r.StdOut) -split "`n")) {
            $l = $line.Trim()
            if ($l -eq '') { continue }
            $p = $l -split '\|'
            if ($p.Count -ge 2) { $map[$p[1]] = $p[0] }   # sha → refname
        }
    }
    return $map
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    $stashes = Get-StashList -RepoPath $repoPath
    if (@($stashes).Count -eq 0) { return $false }
    # 全部已归档 → 不适用（幂等）
    $archived = Get-ArchivedStashRefs -RepoPath $repoPath
    foreach ($s in @($stashes)) {
        if (-not $archived.ContainsKey([string]$s.Sha)) { return $true }
    }
    return $false
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    $stashes = Get-StashList -RepoPath $repoPath
    $items = @()
    foreach ($s in @($stashes)) {
        $items += [ordered]@{ index = [int]$s.Index; ref = [string]$s.Ref; sha = [string]$s.Sha; message = [string]$s.Message }
    }
    return [pscustomobject]@{
        stashes    = $items
        capturedAt = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    if (-not (Test-CleanupApplicability -Repo $Repo)) { return $null }

    $archived = Get-ArchivedStashRefs -RepoPath $repoPath
    $pending = @()
    foreach ($s in @($Snapshot.stashes)) {
        if (-not $archived.ContainsKey([string]$s['sha'])) { $pending += $s }
    }
    if ($pending.Count -eq 0) { return $null }

    $cmds = @()
    foreach ($s in $pending) {
        $cmds += "git update-ref refs/health-archive/stash-$($s['index']) $($s['sha'])"
        $cmds += "git stash show -p $($s['sha']) > <quarantine>/stash-$($s['index']).patch"
    }

    return [pscustomobject]@{
        taskId   = 'StashToBundle'
        repo     = $repoPath
        tier     = 'T2'
        commands = $cmds
        before   = [ordered]@{ stashes = @($pending) }
        expected = "归档 $($pending.Count) 个 stash 为 refs/health-archive/* 与 patch 文件（不删除 stash）"
        undoable = $true
        note     = 'undo 删除 health-archive ref 与 patch；原 stash 不动'
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot

    if (-not (Test-CleanupApplicability -Repo $Repo)) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $quarantineDir = [string]$Script:CurrentQuarantineDir
    $archived = @()
    $patches = @()

    foreach ($s in @($before['stashes'])) {
        $n = [int]$s['index']
        $sha = [string]$s['sha']
        $refName = "refs/health-archive/stash-$n"

        # 1) 包装 ref：即使 stash 被 drop，这个 ref 仍持有该 commit
        $u = Invoke-Git -RepoPath $repoPath -Arguments @('update-ref', $refName, $sha) -TimeoutSec 20
        if (-not $u.Ok) {
            return [pscustomobject]@{
                state = 'failed'
                after = [ordered]@{ archived = $archived }
                error = [ordered]@{ code = 'GIT_FAIL'; msg = "创建 $refName 失败：$([string]$u.StdErr)" }
            }
        }
        $archived += $refName

        # 2) patch 文件落到隔离区（可直接 git apply）
        $patchPath = Join-Path $quarantineDir "stash-$n.patch"
        try {
            $stashSha = $sha
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $Script:GitExe
            $psi.WorkingDirectory = $repoPath
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.RedirectStandardInput = $true
            $psi.CreateNoWindow = $true
            $argList = @('-c', 'core.quotePath=false', 'stash', 'show', '-p', $stashSha)
            if ($PSVersionTable.PSVersion.Major -ge 7) {
                foreach ($a in $argList) { [void]$psi.ArgumentList.Add($a) }
            } else {
                $psi.Arguments = ($argList -join ' ')
            }
            $proc = [System.Diagnostics.Process]::new()
            $proc.StartInfo = $psi
            [void]$proc.Start()
            try { $proc.StandardInput.Close() } catch { }
            $out = $proc.StandardOutput.ReadToEnd()
            $err = $proc.StandardError.ReadToEnd()
            [void]$proc.WaitForExit(60000)
            $code = $proc.ExitCode
            try { $proc.Dispose() } catch { }
            if ($code -eq 0 -and $out.Length -gt 0) {
                [System.IO.File]::WriteAllText($patchPath, $out, (New-Object System.Text.UTF8Encoding($false)))
                $patches += $patchPath
            }
        } catch {
            # patch 导出失败不致命：ref 已持有 commit，信息未丢
        }
    }

    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ archivedRefs = $archived; patchFiles = $patches }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $before = ConvertTo-PropDictionary (Get-PropValue -Object $Action -Name 'before')
    $removed = @()
    $skipped = @()

    foreach ($s in @($before['stashes'])) {
        $n = [int]$s['index']
        $refName = "refs/health-archive/stash-$n"
        # 幂等：ref 不存在 → 跳过
        $cur = Invoke-Git -RepoPath $repoPath -Arguments @('show-ref', '--verify', '--quiet', $refName) -TimeoutSec 15
        if (-not ($cur.Ok -and $cur.ExitCode -eq 0)) { $skipped += $refName; continue }
        $d = Invoke-Git -RepoPath $repoPath -Arguments @('update-ref', '-d', $refName) -TimeoutSec 20
        if ($d.Ok) { $removed += $refName }
        else {
            return [pscustomobject]@{
                state = 'manual_required'
                manualSteps = @("删除 $refName 失败：$([string]$d.StdErr)")
                undoResult = $null
            }
        }
    }

    # patch 文件也从隔离区清掉（属于本动作的产物）
    $quarantineDir = [string]$Script:CurrentQuarantineDir
    foreach ($s in @($before['stashes'])) {
        $p = Join-Path $quarantineDir ("stash-{0}.patch" -f [int]$s['index'])
        try { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue } } catch { }
    }

    if ($removed.Count -eq 0 -and $skipped.Count -gt 0) {
        return [pscustomobject]@{ state = 'noop'; manualSteps = @(); undoResult = @{ skipped = $skipped } }
    }
    return [pscustomobject]@{
        state = 'compensated'
        manualSteps = @()
        undoResult = [ordered]@{ removedRefs = $removed; skipped = $skipped }
    }
}
