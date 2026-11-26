<#
.SYNOPSIS
    CleanUp.RedactUrlCredential —— 移除 remote.*.url 中的内联凭据。

.DESCRIPTION
    关联维度：D7 / D17（凭据泄露 / 配置）。Tier：T2（需快照兜底）。

    做什么：把 `https://user:token@host/repo.git` 改成 `https://host/repo.git`。
    这是防泄露动作：内联凭据在 `.git/config` 里是明文，任何能读仓库目录的人都能拿到。

    安全边界（任务书 6.4 红线 3，本条最容易出事）：
      * 原文（含凭据）**只进隔离区**，且隔离区文件权限继承、内容不落报告；
      * 报告与日志中一律只出现脱敏后的 URL（前4***后4）；
      * undo 用 `git config --replace-all` 精确还原原文。

    绝不 push、绝不改 remote 的其他字段。
#>

function Get-CleanupMeta {
    return [ordered]@{
        id            = 'RedactUrlCredential'
        name          = '移除远程 URL 内联凭据'
        tier          = 'T2'
        dimensions    = @('D7', 'D17')
        appliesWhen   = 'remote.*.url 中含 user:pass@ 形式的内联凭据'
        reversible    = 'yes'
        riskBefore    = 40
        riskAfter     = 15
        requiresCapabilities = @()
        minGitVersion = '2.0'
        summary       = '.git/config 里的内联凭据是明文，任何能读该目录的进程/人都能直接拿走'
        order         = 90
    }
}

# 列出含内联凭据的 remote URL（只读）。返回 [{ Key; Url; Masked }]
function Get-CredentialUrls {
    param([Parameter(Mandatory)][string]$RepoPath)
    $result = @()
    $r = Invoke-Git -RepoPath $RepoPath -Arguments @('config', '--local', '--get-regexp', '^remote\..*\.url$') -TimeoutSec 20
    if (-not $r.Ok) { return ,$result }
    foreach ($line in (([string]$r.StdOut) -split "`n")) {
        $l = $line.Trim()
        if ($l -eq '') { continue }
        $sp = $l.IndexOf(' ')
        if ($sp -le 0) { continue }
        $key = $l.Substring(0, $sp)
        $url = $l.Substring($sp + 1).Trim()
        # 判定：scheme://<userinfo>@host 且 userinfo 非空。
        # 注意：$Matches 在 [regex]::Replace 之后**不会**更新，必须先用 -match
        # 取出 userinfo 再判断，否则会把每个 https URL 都当成含凭据（假阳性）。
        if ($url -match '^([A-Za-z][A-Za-z0-9+.\-]*)://([^/@\s]+)@(.+)$') {
            $userinfo = [string]$Matches[2]
            # 排除误判：userinfo 看起来像主机名（无 ':' 且含 '.' 且不是 token 形态）
            $looksLikeCredential = $userinfo.Contains(':') -or ($userinfo -notmatch '\.')
            if ($looksLikeCredential) {
                $result += [pscustomobject]@{
                    Key      = $key
                    Url      = $url
                    Masked   = [regex]::Replace($url, '(://[^/@\s]+)@', '://***@')
                    UserPart = $userinfo
                }
            }
        }
    }
    return $result
}

# 把 URL 里的 userinfo 去掉，保留 scheme 与 host/path
function Get-RedactedUrl {
    param([string]$Url)
    if ([string]::IsNullOrEmpty($Url)) { return '' }
    return [regex]::Replace($Url, '^(?<scheme>[A-Za-z][A-Za-z0-9+.\-]*://)(?<userinfo>[^/@\s]+)@', '$1')
}

function Test-CleanupApplicability {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot
    if ([string]::IsNullOrEmpty($repoPath)) { return $false }
    return ((Get-Flattened (Get-CredentialUrls -RepoPath $repoPath)).Count -gt 0)
}

function Get-CleanupSnapshot {
    param($Repo)
    $repoPath = [string]$Repo.RepoRoot

    # 把 Get-CredentialUrls 的返回扁平化成真正的记录列表。
    # PowerShell 里"函数返回空数组"经管道会被展开成 1 个 $null 元素；
    # 只过滤 $null 不够（$_ 可能是空数组），必须同时展开内层数组。
    $items = @()
    foreach ($raw in (Get-Flattened (Get-CredentialUrls -RepoPath $repoPath))) {
        if ($null -eq $raw) { continue }
        if ($raw -is [array]) {
            foreach ($inner in $raw) { if ($null -ne $inner) { $items += $inner } }
        } else {
            $items += $raw
        }
    }

    $records = New-Object System.Collections.Generic.List[object]
    foreach ($it in $items) {
        # 没有 Key 属性的对象（理论上不该有）直接跳过，不让它污染快照
        if ($null -eq $it.PSObject.Properties['Key']) { continue }
        # 快照里保留原文（补偿需要精确还原），但只写进隔离区的 journal/manifest，
        # 绝不进 report/HTML —— 结果对象里只放 masked。
        $records.Add([ordered]@{
            key      = [string]$it.Key
            original = [string]$it.Url
            masked   = [string]$it.Masked
            redacted = (Get-RedactedUrl -Url ([string]$it.Url))
        })
    }
    return [pscustomobject]@{
        urls       = @($records.ToArray())
        capturedAt = (Get-Date).ToString('o')
    }
}

function New-CleanupAction {
    param($Repo, $Snapshot)
    $repoPath = [string]$Repo.RepoRoot
    if (-not (Test-CleanupApplicability -Repo $Repo)) { return $null }

    $cmdList = @()
    $maskedList = @()
    foreach ($u in @($Snapshot.urls)) {
        $cmdList += "git config --local --replace-all $($u['key']) '$($u['redacted'])'"
        $maskedList += "$($u['key']) = $($u['masked'])"
    }
    if ($cmdList.Count -eq 0) { return $null }

    # before 里**只放脱敏视图**：该对象会进 plan 文件（可被 agent 读取），
    # 原始凭据只进隔离区备份，不进 plan。
    $before = [ordered]@{ keys = @($Snapshot.urls | ForEach-Object { $_.key }) }

    return [pscustomobject]@{
        taskId   = 'RedactUrlCredential'
        repo     = $repoPath
        tier     = 'T2'
        commands = $cmdList
        before   = $before
        expected = "移除 $($cmdList.Count) 个 URL 的内联凭据：$($maskedList -join '; ')"
        undoable = $true
        note     = '原文备份进隔离区（不落报告）；undo 用 git config --replace-all 还原'
    }
}

function Invoke-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $items = (Get-Flattened (Get-CredentialUrls -RepoPath $repoPath))
    if ($items.Count -eq 0) {
        return [pscustomobject]@{ state = 'noop'; after = @{}; error = $null }
    }

    # 原文备份进隔离区（仅此处出现明文）
    $quarantineDir = [string]$Script:CurrentQuarantineDir
    $actionId = [string](Get-PropValue -Object $Action -Name 'actionId')
    $backupPath = Join-Path $quarantineDir "urlcredential-$actionId.backup.json"
    $backup = @()
    foreach ($it in $items) {
        $backup += [ordered]@{ key = [string]$it.Key; original = [string]$it.Url }
    }
    try {
        [System.IO.File]::WriteAllText($backupPath, (ConvertTo-Json -InputObject $backup -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        return [pscustomobject]@{
            state = 'failed'; after = $null
            error = [ordered]@{ code = 'EACCES'; msg = "凭据备份失败（拒绝在无备份情况下改写）：$($_.Exception.Message)" }
        }
    }

    $changed = @()
    $maskedChanged = @()
    foreach ($it in $items) {
        $redacted = Get-RedactedUrl -Url ([string]$it.Url)
        $r = Invoke-Git -RepoPath $repoPath -Arguments @('config', '--local', '--replace-all', [string]$it.Key, $redacted) -TimeoutSec 20
        if (-not $r.Ok) {
            return [pscustomobject]@{
                state = 'failed'
                after = [ordered]@{ changed = $changed; backup = $backupPath }
                error = [ordered]@{ code = 'GIT_FAIL'; msg = "改写 $($it.Key) 失败：$([string]$r.StdErr)" }
            }
        }
        $changed += [string]$it.Key
        $maskedChanged += [string]$it.Masked
    }

    # after 只放脱敏值
    return [pscustomobject]@{
        state = 'applied_ok'
        after = [ordered]@{ changed = $changed; masked = $maskedChanged; backup = $backupPath }
        error = $null
    }
}

function Undo-CleanupApply {
    param($Repo, $Action, $Journal)
    $repoPath = [string]$Repo.RepoRoot
    $quarantineDir = [string]$Script:CurrentQuarantineDir
    $actionId = [string](Get-PropValue -Object $Action -Name 'actionId')
    $backupPath = Join-Path $quarantineDir "urlcredential-$actionId.backup.json"

    if (-not (Test-Path -LiteralPath $backupPath)) {
        return [pscustomobject]@{
            state = 'manual_required'
            manualSteps = @("找不到凭据备份 $backupPath，无法自动还原（请手工执行 git config 补回凭据）")
            undoResult = $null
        }
    }

    try {
        $backup = [System.IO.File]::ReadAllText($backupPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    } catch {
        return [pscustomobject]@{
            state = 'manual_required'
            manualSteps = @("凭据备份解析失败：$($_.Exception.Message)")
            undoResult = $null
        }
    }

    $restored = @()
    foreach ($b in @($backup)) {
        $key = [string]$b.key
        $orig = [string]$b.original
        # 幂等：当前值已等于原文 → 跳过
        $cur = Invoke-Git -RepoPath $repoPath -Arguments @('config', '--local', '--get', $key) -TimeoutSec 15
        if ($cur.Ok -and ([string]$cur.StdOut).Trim() -eq $orig) { continue }
        $r = Invoke-Git -RepoPath $repoPath -Arguments @('config', '--local', '--replace-all', $key, $orig) -TimeoutSec 20
        if (-not $r.Ok) {
            return [pscustomobject]@{
                state = 'manual_required'
                manualSteps = @("还原 $key 失败：$([string]$r.StdErr)")
                undoResult = $null
            }
        }
        $restored += $key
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
