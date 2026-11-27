<#
.SYNOPSIS
    企业级 Git 仓库全局深度健康诊断脚本（零第三方运行依赖）。

.DESCRIPTION
    在 Windows 环境下全盘自动发现所有 Git 仓库（含嵌套仓库、Submodule、Linked Worktree、
    Bare 仓库），并执行多维度的健康度、安全性与规范性审查，最终输出结构化 JSON / HTML 报告。

    核心工程底线：
      * 全盘发现与嵌套支持：枚举本地物理/逻辑磁盘，排除网络挂载与光驱；递归兼容
        `.git` 目录（普通仓库）与 `.git` 文件（Submodule / Worktree）。
      * 权限隔离与防污染：只读探针模式，Access Denied 静默捕获并记入跳过列表，绝不提权；
        所有 Git 调用强制附加 `--no-optional-locks`，并设置 GIT_OPTIONAL_LOCKS=0，
        确保绝不留下 index.lock 等锁文件。
      * 性能分级机制：检测维度分为 L1（轻量，默认执行）与 L2（重量，按需/高风险触发）。
      * 强鲁棒性与超时控制：每个 Git 子进程设硬超时，单仓库异常沙箱隔离，全局扫描不中断。

    检测维度：任务书 10 大维度 + 研读权威源码后补充的 15 项盲点维度（D11–D25）。
    权威参考源码见同目录 `_reference_repos/`，设计说明见 `Git-Repo-Health-架构设计.md`。

    兼容 Windows PowerShell 5.1（DSH 自带）与 PowerShell 7.x：单内核 + 运行时能力探测，
    差异（长路径、编码、无 --no-optional-locks 等）全部在运行时分流并在启动横幅显式打印，
    不再维护第二套并发实现（ForEach-Object -Parallel 运行于独立 runspace、不继承函数定义，
    已在 P0-0 中移除）。并发统一使用 Runspace 池。

.PARAMETER ScanPath
    指定扫描根路径（可多个）。缺省时枚举全部本地物理/逻辑磁盘（DriveType=3）。

.PARAMETER ExcludePath
    扫描时排除的路径前缀（可多个）。默认自动排除报告输出目录。

.PARAMETER ExcludeDir
    遍历时跳过的目录名（可多个）。默认仅 `.git`（防止递归进入对象库）。

.PARAMETER FollowLinks
    是否跟随符号链接 / 重解析点。默认跳过以防环路。

.PARAMETER MaxDepth
    递归深度上限。0 表示不限深度。

.PARAMETER MaxConcurrency
    并发诊断线程数，用于控制磁盘 I/O 压力。默认 min(4, CPU 核心数)。

.PARAMETER TimeoutSec
    单个 Git 子进程硬超时（秒）。默认 20。

.PARAMETER RepoTimeoutSec
    单个仓库整体诊断超时（秒）。默认 120。

.PARAMETER L2
    显式开启 L2 深度检测（全盘慎用，可能耗时数分钟）。

.PARAMETER L2OnHighRisk
    L1 判为高风险（High）的仓库自动补跑 L2。默认开启。

.PARAMETER ZombieDays
    超过该天数无提交即判定为僵尸仓库。默认 365。

.PARAMETER StaleDays
    超过该天数无提交即判定为停滞仓库。默认 90。

.PARAMETER LargeBlobMB
    历史大文件（Blob）判定阈值（MB）。默认 10。

.PARAMETER HotspotCommits
    热点统计取样的最近提交数。默认 200。

.PARAMETER SecretScanFiles
    L1 工作区敏感信息扫描的最大文件数。默认 500。

.PARAMETER SecretScanHistory
    L2 历史敏感信息扫描的最大提交数。默认 200。

.PARAMETER OutDir
    报告输出目录。默认 `.\GitHealthReport`，自动创建时间戳子目录。

.PARAMETER Format
    报告格式：Json / Html / Both / All。默认 Json（面向 Agent 的机器可读主产物）。
    Json 产出 report.json（results）+ skipped.json；Html 产出 summary.html；
    Both 与 All 等价 = Json + Html，保留 All 作为任务书约定的兼容别名。
    HTML 与 JSON 同源渲染；CSV 已移除（旧调用传 -Format Csv 会被拒绝）。

.PARAMETER NoDefaultExcludes
    关闭内置默认排除目录黑名单（node_modules、AppData、WinSxS、$Recycle.Bin 等）。

.PARAMETER MaxScanDirs
    遍历目录数上限，超过则截断并在报告 Meta 中标记不完整（默认 300000）。

.PARAMETER RemoteTimeoutSec
    D19 网络请求（git ls-remote）的独立超时，默认 5 秒，不复用 TimeoutSec。

.PARAMETER FsckTimeoutSec
    git fsck 的独立超时，默认 120 秒（大仓库 fsck 较慢，避免误判 Timeout）。

.PARAMETER CircuitBreakerThreshold
    连续 N 个仓库全部维度失败即熔断停止，禁止安静产出空报告。默认 5。

.PARAMETER CheckRemoteHead
    显式开启 D19 的远程 HEAD 网络比对（默认关闭，避免离线机每仓库吃满超时）。

.PARAMETER Cache
    启用增量缓存：HEAD 与 .git/index mtime 未变且上次为低风险时复用上次结果。

.PARAMETER NoCache
    禁用增量缓存。

.PARAMETER NoProgress
    关闭 Write-Progress 进度显示。

.PARAMETER LogDir
    日志输出目录。默认取脚本同目录下的 logs/（即 skill 包内 logs/）；
    该目录不可写时自动降级到 %TEMP%\GitHealth\logs\ 并在控制台 WARN 一次。

.PARAMETER LogLevel
    日志级别阈值：Off / Error / Warn / Info / Debug。默认 Info（Debug 默认沉默）。

.PARAMETER MaxLogMB
    单个日志文件上限（MB），超出后轮转为 .1 / .2 / .3。默认 20。

.PARAMETER KeepLogs
    同类日志保留的 run 数，超出删除最旧的。默认 20。

.PARAMETER NoLog
    完全关闭日志落盘，仅输出到控制台。

.PARAMETER MaxJsonBytes
    results.json 单文件字节上限，0 表示不限。超出时在 meta 标记 truncated=true
    并把仓库数组分片到 repos-N.json，绝不静默截断单仓库记录。默认 0。

.PARAMETER LibraryMode
    内部参数：并发调度在 Runspace 中以库模式加载本脚本时使用，不执行主流程。

.EXAMPLE
    # 全盘 L1 快速扫描，输出 JSON（机器读）+ HTML（人看）
    .\Git-Repo-Health-Diagnostic.ps1

.EXAMPLE
    # 指定路径、开启 L2、并发 6、输出到 D:\Reports
    .\Git-Repo-Health-Diagnostic.ps1 -ScanPath D:\Work -L2 -MaxConcurrency 6 -OutDir D:\Reports

.EXAMPLE
    # 只导出 JSON，关闭进度
    .\Git-Repo-Health-Diagnostic.ps1 -Format Json -NoProgress

.NOTES
    作者：基础设施架构组   版本：2.0.0
    参考源码：arzzen/git-quick-stats、fboender/multi-git-status、foriequal0/git-trim、
             github/git-sizer、newren/git-filter-repo、gitleaks/gitleaks、git-lfs/git-lfs
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
param(
    [Parameter(ValueFromPipeline = $true)][string[]]$ScanPath,
    [string[]]$ExcludePath,
    [string[]]$ExcludeDir = @('.git'),
    [switch]$NoDefaultExcludes,
    [switch]$FollowLinks,
    [int]$MaxDepth = 0,
    [int]$MaxScanDirs = 300000,
    [int]$MaxConcurrency = 0,
    [int]$TimeoutSec = 20,
    [int]$RepoTimeoutSec = 120,
    [int]$RemoteTimeoutSec = 5,
    [int]$FsckTimeoutSec = 120,
    [int]$CircuitBreakerThreshold = 5,
    # 同时存活的 git 子进程上限；0 表示自动取 CPU 核数（4 核及以上建议保持自动）
    [int]$GitProcessSlots = 0,
    [switch]$L2,
    [switch]$L2OnHighRisk = $true,
    # 显式关闭“高风险仓库自动补跑 L2”。命令行传 `-L2OnHighRisk:$false` 在 PS 5.1
    # 的 -File 参数解析下会被当成字符串而报转换错误，故提供独立的否定开关。
    [switch]$NoL2OnHighRisk,
    [switch]$CheckRemoteHead,
    [int]$ZombieDays = 365,
    [int]$StaleDays = 90,
    [int]$LargeBlobMB = 10,
    [int]$HotspotCommits = 200,
    [int]$SecretScanFiles = 500,
    [int]$SecretScanHistory = 200,
    [string]$OutDir,
    [ValidateSet('Json', 'Html', 'Both', 'All')][string]$Format = 'Both',
    # ---- G1 日志（任务书 4.1 / 4.2 / 4.3）----
    [string]$LogDir,
    [string]$LogFile,
    [switch]$NoLogFile,
    [switch]$LogVerbose,
    [switch]$Quiet,
    [ValidateSet('Off', 'Error', 'Warn', 'Info', 'Debug')][string]$LogLevel = 'Info',
    [int]$MaxLogMB = 20,
    [int]$KeepLogs = 20,
    [switch]$NoLog,
    # ---- G4 人面渲染（任务书 4.3 / 5.2）----
    [switch]$Html,
    [switch]$NoHtml,
    [switch]$RequireHtml,
    [string]$Python,
    # ---- G2 JSON 大对象保护（任务书 5.2）----
    [long]$MaxJsonBytes = 0,
    [switch]$Cache,
    [switch]$NoCache,
    [switch]$NoProgress,
    [switch]$LibraryMode
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# 将控制台输出编码设为 UTF-8，避免中文在部分终端（尤其 Windows Terminal / UTF-8 代码页）下乱码。
# 非交互或无控制台环境可能失败，故静默忽略。
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ============================================================================
# 0. 常量与全局配置
# ============================================================================

$Script:Version = '2.0.0'

# Git 可执行文件：优先使用 PATH 中的 git，找不到则回退为字面量 'git'
$Script:GitExe = 'git'
$g = Get-Command git -ErrorAction SilentlyContinue
if ($g) { $Script:GitExe = $g.Source }

# 敏感信息检测规则（提取自 gitleaks/gitleaks 的 config.Rule 结构：
# Regex + Entropy（香农信息熵阈值）+ Keywords 预过滤）。
# Entropy=0 表示该规则不做熵门槛（如私钥块本身即强特征）。
$Script:SecretRules = @(
    @{ Id = 'aws-access-key';          Pattern = '\b((?:A3T[A-Z0-9]|AKIA|ASIA|ABIA|ACCA)[A-Z2-7]{16})\b'; Entropy = 3.0; Keywords = @('AKIA','ASIA','A3T','ABIA','ACCA') }
    @{ Id = 'github-pat';              Pattern = 'ghp_[0-9a-zA-Z]{36}';                                    Entropy = 3.0; Keywords = @('ghp_') }
    @{ Id = 'github-fine-grained-pat'; Pattern = 'github_pat_\w{82}';                                      Entropy = 3.0; Keywords = @('github_pat_') }
    @{ Id = 'github-oauth';            Pattern = 'gho_[0-9a-zA-Z]{36}';                                    Entropy = 3.0; Keywords = @('gho_') }
    @{ Id = 'github-app-token';        Pattern = '(?:ghu|ghs)_[0-9a-zA-Z]{36}';                            Entropy = 3.0; Keywords = @('ghu_','ghs_') }
    @{ Id = 'github-refresh-token';    Pattern = 'ghr_[0-9a-zA-Z]{36}';                                    Entropy = 3.0; Keywords = @('ghr_') }
    @{ Id = 'google-api-key';          Pattern = 'AIza[0-9A-Za-z\-_]{35}';                                 Entropy = 3.0; Keywords = @('AIza') }
    @{ Id = 'slack-token';             Pattern = 'xox[baprs]-[0-9A-Za-z-]{10,72}';                          Entropy = 3.0; Keywords = @('xox') }
    @{ Id = 'stripe-secret-key';       Pattern = 'sk_(?:live|test)_[0-9a-zA-Z]{24,}';                      Entropy = 3.0; Keywords = @('sk_') }
    @{ Id = 'jwt';                     Pattern = 'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}'; Entropy = 3.0; Keywords = @('eyJ') }
    @{ Id = 'gitlab-pat';              Pattern = 'glpat-[0-9A-Za-z\-_]{20}';                                Entropy = 3.0; Keywords = @('glpat-') }
    @{ Id = 'azure-storage-key';       Pattern = 'AccountKey=[A-Za-z0-9+/=]{86}';                           Entropy = 3.0; Keywords = @('AccountKey') }
    @{ Id = 'sendgrid-api-key';        Pattern = 'SG\.[A-Za-z0-9_-]{16}\.[A-Za-z0-9_-]{40}';                 Entropy = 3.0; Keywords = @('SG.') }
    @{ Id = 'twilio-api-key';          Pattern = 'SK[0-9a-fA-F]{32}';                                      Entropy = 3.0; Keywords = @('SK') }
    @{ Id = 'generic-api-key';         Pattern = '(?i)(?:(?:access|auth|api|credential|creds|key|passw(?:or)?d|secret|token)[A-Za-z0-9_.\-]*\s*[:=]\s*["'']?)([\w.\-=]{10,150}|[a-z0-9][a-z0-9+/]{11,}={0,3})'; Entropy = 3.5; Keywords = @('access','api','auth','key','credential','creds','passwd','password','secret','token') ; RequireAny = '=:' }
)

# 通用误报抑制（提取自 gitleaks 全局 Allowlist 的思路：占位符、纯字母、路径等）
$Script:SecretAllowPatterns = @(
    '(?i)^true$', '(?i)^false$', '(?i)^null$', '(?i)^undefined$',
    '^\$\d+$', '^\$\{\d+}$', '^\$\{?[A-Za-z_]+\}$', '^\$\{[A-Za-z_.]+\}$',
    '^\{\d{0,2}}$', '^%[+\-# 0]?[bcdeEfFgGoOpqstTUvxX]$',
    '^[a-zA-Z_.\-]+$',                                   # 纯字母/下划线/点/横线，低熵标识符
    '(?i)^(?:example|sample|placeholder|test|dummy|changeme|your[-_]?key|xxx+)$'
)

# 多行强特征规则（私钥块等）：逐行匹配永远不可能命中，必须对整文件做一次匹配（P1）。
# 因此与上面的单行规则分开维护。
$Script:SecretFileRules = @(
    @{ Id = 'ssh-private-key'; Pattern = '(?i)-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----[\s\S-]{64,}?KEY(?: BLOCK)?-----'; Entropy = 0.0; Keywords = @('-----BEGIN') }
)

# ---------------------------------------------------------------------------
# 运行时能力探测（P0-1 / 双栈差异）：任何依赖 Git 版本或宿主版本的行为，都必须
# 先探测再分流，绝不在缺少能力时硬失败，也绝不安静降级。
# ---------------------------------------------------------------------------
$Script:GitVersionText = $null
$Script:GitVersionMajor = 0
$Script:GitVersionMinor = 0
$Script:GitSupportsNoOptionalLocks = $false     # --no-optional-locks 需 Git >= 2.15
$Script:GitSupportsLongPaths = $false            # >260 路径是否可用
$Script:RuntimeBanner = @()

# 报告字段统一截断：Excel 单元格上限 32767，这里保守截到 2000 并标注（P1）。
function Limit-Text {
    param([string]$Text, [int]$Max = 2000)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    if ($Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max) + '...[truncated]'
}

# 密钥脱敏：只保留前 4 后 4，中间 ***（P0-5）。报告的职责是告警，不是复制密钥。
function Protect-SecretValue {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    if ($Value.Length -le 10) { return '******' }
    return $Value.Substring(0, 4) + '***' + $Value.Substring($Value.Length - 4)
}

# URL 内联凭据脱敏：scheme://user:pass@host → scheme://***@host
function Protect-UrlCredential {
    param([string]$Url)
    if ([string]::IsNullOrEmpty($Url)) { return $Url }
    return [regex]::Replace($Url, '(://[^/@\s]+)@', '://***@')
}

# D7 预筛：二进制 / 媒体 / 压缩包 / 构建产物 / 锁文件不值得做密钥扫描（P0-9 + 性能 8）
$Script:SecretScanExtDeny = @(
    '.png','.jpg','.jpeg','.gif','.bmp','.ico','.webp','.tif','.tiff','.psd',
    '.mp3','.mp4','.avi','.mov','.mkv','.wav','.flac','.ogg','.webm',
    '.zip','.7z','.rar','.gz','.bz2','.xz','.tar','.tgz','.cab','.iso',
    '.exe','.dll','.so','.dylib','.pdb','.lib','.obj','.class','.jar','.pyc',
    '.woff','.woff2','.ttf','.otf','.eot','.pdf','.doc','.docx','.xls','.xlsx','.ppt','.pptx',
    '.pack','.idx','.min.js','.min.css','.map','.lock'
)
function Test-SecretScanCandidate {
    param([string]$RelativePath)
    if ([string]::IsNullOrEmpty($RelativePath)) { return $false }
    $n = $RelativePath.ToLowerInvariant()
    foreach ($ext in $Script:SecretScanExtDeny) {
        if ($n.EndsWith($ext, [System.StringComparison]::Ordinal)) { return $false }
    }
    # 第三方 / 构建目录内的文件默认跳过
    if ($n -match '(^|/)(node_modules|vendor|third_party|bower_components|packages|dist|build|\.pnpm-store|__pycache__)(/|$)') { return $false }
    return $true
}

# 整文件级规则匹配（多行强特征）
function Test-SecretFileRule {
    param([string]$Text, [hashtable]$Rule)
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    if ($Rule.Keywords) {
        $hitKw = $false
        foreach ($kw in $Rule.Keywords) {
            if ($Text.IndexOf([string]$kw, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hitKw = $true; break }
        }
        if (-not $hitKw) { return $false }
    }
    $re = Get-SecretRuleRegex -Rule $Rule
    return $re.IsMatch($Text)
}

# 探测 git --version 与宿主 .NET 能力，填充 $Script:GitSupports* 与启动横幅。
# 库模式（Runspace 内 dot-source）也会执行，保证并发线程里的 Invoke-Git 拿到同样的判据。
function Initialize-GitCapabilities {
    # 防污染 / 防挂起环境变量：写进本进程环境，所有 git 子进程自动继承。
    # 放在这里而不是每进程设置，是因为物化整份 Environment 字典实测每次约 60ms。
    $env:GIT_OPTIONAL_LOCKS = '0'
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:GCM_INTERACTIVE = 'never'
    $env:GIT_ASKPASS = 'echo'
    $env:SSH_ASKPASS = 'echo'
    $env:GIT_SSH_COMMAND = 'ssh -oBatchMode=yes -oConnectTimeout=5 -oNumberOfPasswordPrompts=0'
    $env:LC_ALL = 'C'
    $Script:GitSupportsNoOptionalLocks = $false
    $Script:GitVersionText = $null
    $Script:GitVersionMajor = 0
    $Script:GitVersionMinor = 0
    try {
        $r = Invoke-GitOut -RepoPath (Get-Location).Path -GitArgs @('--version') -TimeoutSec 10
        if ($r.Ok -and $r.Lines.Count -ge 1) {
            $Script:GitVersionText = ([string]$r.Lines[0]).Trim()
            if ($Script:GitVersionText -match '(\d+)\.(\d+)(?:\.(\d+))?') {
                $Script:GitVersionMajor = [int]$Matches[1]
                $Script:GitVersionMinor = [int]$Matches[2]
                $Script:GitSupportsNoOptionalLocks =
                    ($Script:GitVersionMajor -gt 2) -or
                    ($Script:GitVersionMajor -eq 2 -and $Script:GitVersionMinor -ge 15)
            }
        }
    } catch { }

    # 长路径：PS7(.NET 8) 可用；PS5.1 即使 OS 开了 LongPathsEnabled，pwsh.exe 之外的
    # powershell.exe manifest 未声明 longPathAware，仍会抛 PathTooLongException。
    $Script:GitSupportsLongPaths = ($PSVersionTable.PSVersion.Major -ge 7)

    $gitShort = 'unknown'
    if ($Script:GitVersionText) { $gitShort = $Script:GitVersionText -replace '^git version\s+', '' }
    $nol = 'OFF(降级)'
    if ($Script:GitSupportsNoOptionalLocks) { $nol = 'ON' }
    $lp = 'OFF'
    if ($Script:GitSupportsLongPaths) { $lp = 'ON' }
    $enc = 'UTF8(BOM)'
    if ($PSVersionTable.PSVersion.Major -ge 7) { $enc = 'utf8BOM' }
    $Script:RuntimeBanner = @(
        "Runtime=$($PSVersionTable.PSVersion) | LongPath=$lp | Git=$gitShort | NoOptionalLocks=$nol | Parallel=Runspace | Encoding=$enc"
    )
}

# ============================================================================
# 1. 通用工具函数
# ============================================================================

# 日志输出。Level: Info / Warn / Error / Debug
# ============================================================================
# G1 · 日志子系统
# ----------------------------------------------------------------------------
# 设计依据：
#   * Unix Rule of Repair（"fail noisily"）+ Rule of Silence（"无事可报则沉默"）
#     —— E. S. Raymond, The Art of Unix Programming, 2003。
#     分级日志：Error 必响，Debug 默认沉默。
#   * 落盘位置决策树（任务书 4.1）：-LogDir → 包内 logs/ → 只读时降级 %TEMP%。
#   * 硬约束：日志目录若在被扫描根之下，必须与 OutDir 一样加入排除前缀，
#     否则下次扫描会把日志当内容，日志自我繁殖。
# ============================================================================

# 日志级别权重：数值越大越严重，用于 -LogLevel 阈值过滤。
$Script:LogLevelRank = @{ 'Debug' = 10; 'Info' = 20; 'Warn' = 30; 'Error' = 40; 'Fatal' = 50; 'Off' = 99 }

# 日志文件的当前状态（每次 run 初始化一次）。$null 表示未启用落盘。
$Script:LogState = $null

# ============================================================================
# G5 · runtime 落点（任务书 4.4）
# ----------------------------------------------------------------------------
# 默认根 = skill 包内 ./runtime/（logs / reports / quarantine / cache 四个子目录）。
# 包目录只读或不可写时**整体**降级到 %LOCALAPPDATA% 下的 GitHealth runtime 目录，
# 并让调用方在 JSON 记 locationDegraded=true —— 降级必须显式可见，不静默。
# ============================================================================
# 控制台唯一出口（DB-3 / R-1）：只允许三类行进入 stdout。
#   Count  —— 计数型摘要行（-Quiet 时也保留）
#   Banner —— 启动横幅 / 环境信息 / 报告路径（-Quiet 时抑制）
#   Error  —— 失败提示（永远保留）
# 逐仓库、逐维度、逐分支、逐动作的明细一律不得经过这里：它们唯一的去处是
# JSON / *.log，再由 HTML 呈现（R-2 明细下沉）。
$Script:ConsoleQuiet = $false
function Write-Console {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [ValidateSet('Count','Banner','Error')][string]$Kind = 'Count',
        [string]$Color
    )
    if ($Kind -eq 'Banner' -and $Script:ConsoleQuiet) { return }
    if ([string]::IsNullOrEmpty($Text)) { Write-Host ''; return }
    if ([string]::IsNullOrEmpty($Color)) { Write-Host $Text } else { Write-Host $Text -ForegroundColor $Color }
}

# 运行日志复制进报告目录（任务书 3.1：audit-<ts>.log 属于机器面文件清单）。
# 渲染器只读 --report-dir，因此日志必须在报告目录里有落点，HTML 才有日志面板。
function Copy-RunLogToReportDir {
    param([Parameter(Mandatory)][string]$ReportDir)
    if ($null -eq $Script:LogState -or -not $Script:LogState.Enabled) { return }
    try {
        $src = [string]$Script:LogState.Path
        if ([string]::IsNullOrEmpty($src) -or -not (Test-Path -LiteralPath $src)) { return }
        # 用 runId 而不是时间戳：同一 run 的第二次复制覆盖第一次，避免报告目录里
        # 出现两份几乎相同的日志，让人面日志面板出现重复行。
        $dst = Join-Path $ReportDir ("{0}-{1}.log" -f $Script:LogState.Kind, $Script:LogState.RunId)
        [System.IO.File]::Copy($src, $dst, $true)
        return $dst
    } catch { return $null }
}

function Resolve-GitHealthRuntime {
    $candidates = New-Object System.Collections.Generic.List[object]
    # runtime 根必须正好是 skill 根：
    #   打包布局：$PSScriptRoot = <skill>\scripts   → skill 根 = 父级
    #   开发布局：$PSScriptRoot = <开发根>           → skill 根 = 自身（开发根就是包根）
    # 只上跳"一级且在 scripts/ 下时才跳"，既不漏跳也不多跳。
    $skillRoot = $null
    try {
        if ((Split-Path -Leaf $PSScriptRoot) -eq 'scripts') {
            $skillRoot = Split-Path -Parent $PSScriptRoot
        } else {
            $skillRoot = $PSScriptRoot
        }
    } catch { $skillRoot = $null }
    if (-not [string]::IsNullOrEmpty($skillRoot)) {
        $candidates.Add([pscustomobject]@{ Dir = (Join-Path $skillRoot 'runtime'); Degraded = $false })
    }
    if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
        $candidates.Add([pscustomobject]@{ Dir = (Join-Path (Join-Path $env:LOCALAPPDATA 'GitHealth') 'runtime'); Degraded = $true })
    }

    $lastReason = '无法解析任何 runtime 候选目录'
    foreach ($c in $candidates) {
        try {
            $sub = @('logs', 'reports', 'quarantine', 'cache')
            foreach ($name in $sub) {
                $dir = Join-Path $c.Dir $name
                if (-not (Test-Path -LiteralPath $dir)) {
                    $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
                }
            }
            $probe = Join-Path $c.Dir ('.write-probe-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            $root = [System.IO.Path]::GetFullPath($c.Dir)
            return [pscustomobject]@{
                Root       = $root
                Logs       = (Join-Path $root 'logs')
                Reports    = (Join-Path $root 'reports')
                Quarantine = (Join-Path $root 'quarantine')
                Cache      = (Join-Path $root 'cache')
                Degraded   = [bool]$c.Degraded
                Reason     = $(if ($c.Degraded) { $lastReason } else { $null })
            }
        } catch {
            $lastReason = "runtime 候选不可写：$($_.Exception.Message)"
        }
    }
    return [pscustomobject]@{
        Root = $null; Logs = $null; Reports = $null; Quarantine = $null; Cache = $null
        Degraded = $true; Reason = $lastReason
    }
}

# 计算可用的日志目录。返回 { Dir; Degraded; Reason }。
# 决策树：显式 -LogDir → 包内 logs/ → %TEMP%\GitHealth\logs\（降级）。
function Resolve-LogDirectory {
    param([string]$RequestedDir)

    # 1. 显式指定：不可写也直接报错，不静默换地方（用户明确要求了位置）
    if (-not [string]::IsNullOrEmpty($RequestedDir)) {
        $abs = $null
        try { $abs = [System.IO.Path]::GetFullPath($RequestedDir) } catch { $abs = $RequestedDir }
        try {
            if (-not (Test-Path -LiteralPath $abs)) { $null = New-Item -ItemType Directory -Path $abs -Force -ErrorAction Stop }
            # 真实写探针：只测 Test-Path 不够，只读目录 Test-Path 仍为真
            $probe = Join-Path $abs ('.write-probe-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Dir = $abs; Degraded = $false; Reason = $null }
        } catch {
            return [pscustomobject]@{ Dir = $abs; Degraded = $false; Reason = "显式 -LogDir 不可写：$($_.Exception.Message)"; Failed = $true }
        }
    }

    # 2. runtime/logs（任务书 4.4 默认落点；包目录只读时整体降级 LOCALAPPDATA）
    $rt = $Script:Runtime
    if ($null -eq $rt) { $rt = Resolve-GitHealthRuntime; $Script:Runtime = $rt }
    if ($null -ne $rt -and -not [string]::IsNullOrEmpty($rt.Logs)) {
        try {
            $probe = Join-Path $rt.Logs ('.write-probe-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Dir = [System.IO.Path]::GetFullPath($rt.Logs); Degraded = [bool]$rt.Degraded; Reason = $rt.Reason }
        } catch {
            $reason = "runtime/logs 不可写：$($_.Exception.Message)"
        }
    } else {
        $reason = $(if ($null -ne $rt) { [string]$rt.Reason } else { '无法解析 runtime 目录' })
    }

    # 3. 最后兜底：TEMP 下的 GitHealth/logs
    $tempDir = Join-Path (Join-Path $env:TEMP 'GitHealth') 'logs'
    try {
        if (-not (Test-Path -LiteralPath $tempDir)) { $null = New-Item -ItemType Directory -Path $tempDir -Force -ErrorAction Stop }
        return [pscustomobject]@{ Dir = [System.IO.Path]::GetFullPath($tempDir); Degraded = $true; Reason = $reason }
    } catch {
        # 连 TEMP 都写不了：放弃落盘，仅控制台
        return [pscustomobject]@{ Dir = $null; Degraded = $true; Reason = "$reason；TEMP 亦不可写：$($_.Exception.Message)" }
    }
}

# 初始化本次 run 的日志状态。$Kind = 'audit'（诊断）| 'apply'（清理）| 'plan'（计划）
function Initialize-Logging {
    param(
        [ValidateSet('audit','apply','plan')][string]$Kind = 'audit',
        [string]$LogDir,
        [string]$LogFile,
        [switch]$NoLogFile,
        [switch]$LogVerbose,
        [ValidateSet('Off','Error','Warn','Info','Debug')][string]$LogLevel = 'Info',
        [int]$MaxLogMB = 20,
        [int]$KeepLogs = 20,
        [switch]$NoLog
    )

    $verboseFile = ([bool]$LogVerbose -or $LogLevel -eq 'Debug')
    $fileRank = [int]$Script:LogLevelRank[$LogLevel]
    if ($verboseFile -and $fileRank -gt 10) { $fileRank = 10 }

    $Script:LogState = [pscustomobject]@{
        Enabled     = $false
        Disabled    = $false
        Dir         = $null
        Path        = $null
        ErrorPath   = $null
        Kind        = $Kind
        Level       = $LogLevel
        LevelRank   = $fileRank
        LogVerbose  = $verboseFile
        MaxBytes    = [long]$MaxLogMB * 1MB
        KeepLogs    = $KeepLogs
        Degraded    = $false
        Written     = 0
        FatalCount  = 0
        ErrorCount  = 0
        WarnCount   = 0
        InfoCount   = 0
        DebugCount  = 0
        RunId       = (Get-Date).ToString('yyyyMMdd-HHmmss')
        Mutex       = New-Object System.Object
    }

    # -NoLogFile / -NoLog：显式关闭落盘。不是错误，HTML 日志面板会显示"日志未落盘"。
    if ($NoLog -or $NoLogFile -or $LogLevel -eq 'Off') {
        $Script:LogState.Disabled = $true
        return $Script:LogState
    }

    # -LogFile：显式文件路径，非空则必定落盘；父目录不可写即失败（不静默换地方）。
    if (-not [string]::IsNullOrEmpty($LogFile)) {
        $absFile = $null
        try { $absFile = [System.IO.Path]::GetFullPath($LogFile) } catch { $absFile = $LogFile }
        $parent = Split-Path -Parent $absFile
        $res = Resolve-LogDirectory -RequestedDir $parent
        if ($null -eq $res.Dir -or [bool]$res.Failed) {
            Write-Warning "[G1] -LogFile 不可写，日志无法落盘：$($res.Reason)"
            $Script:LogState.Disabled = $true
            return $Script:LogState
        }
        $Script:LogState.Dir = $res.Dir
        $Script:LogState.Path = $absFile
        $Script:LogState.ErrorPath = Join-Path $res.Dir 'error-latest.log'
        $Script:LogState.Enabled = $true
        $Script:LogState.Degraded = [bool]$res.Degraded
    } else {
        $res = Resolve-LogDirectory -RequestedDir $LogDir
        if ($null -eq $res.Dir) {
            # 完全无法落盘：控制台 WARN 一次（Rule of Repair：失败要响）
            Write-Warning "[G1] 日志无法落盘，仅输出到控制台：$($res.Reason)"
            $Script:LogState.Disabled = $true
            return $Script:LogState
        }
        $stamp = $Script:LogState.RunId
        $prefix = $Kind
        $name = "$prefix-$stamp-p$PID.log"
        $Script:LogState.Dir = $res.Dir
        $Script:LogState.Path = Join-Path $res.Dir $name
        $Script:LogState.ErrorPath = Join-Path $res.Dir 'error-latest.log'
        $Script:LogState.Enabled = $true
        $Script:LogState.Degraded = [bool]$res.Degraded
    }

    # 降级必须在控制台响一次，并写入首行日志说明原因
    if ($res.Degraded) {
        Write-Warning "[G1] skill 包内 runtime/logs 不可写，已降级到 $($res.Dir)（原因：$($res.Reason)）"
        Write-Log -Message "日志降级：$($res.Reason)；实际目录 $($res.Dir)" -Level 'Warn' -Scope 'export'
    }

    # 轮转：保留最近 $KeepLogs 个 run 的同类日志
    try {
        $old = @(Get-ChildItem -LiteralPath $res.Dir -Filter "$prefix-*.log" -File -ErrorAction SilentlyContinue |
                 Sort-Object -Property LastWriteTimeUtc -Descending)
        if ($old.Count -ge $KeepLogs) {
            foreach ($f in ($old | Select-Object -Skip ([Math]::Max(0, $KeepLogs - 1)))) {
                try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue } catch { }
            }
        }
    } catch { }

    # 立刻写 RUN_START：即使后续一次 Write-Log 都不发生（干净机器、无告警），
    # 日志文件也必须存在且非空，否则调用方无法区分"没日志"与"没跑过"。
    Write-Log -Message ("RUN_START kind={0} version={1} pid={2} ps={3}" -f $Kind, $Script:Version, $PID, $PSVersionTable.PSVersion.ToString()) -Level 'Info' -Scope 'export'

    return $Script:LogState
}

# 追加写一行日志。独占打开失败按 3 次短退避重试（多进程并发写同一目录）。
function Write-LogFileLine {
    param([string]$Path, [string]$Line)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Line + "`r`n")
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush() } finally { $fs.Dispose() }
            return $true
        } catch {
            if ($attempt -lt 2) { Start-Sleep -Milliseconds (50 * [Math]::Pow(4, $attempt)) }
        }
    }
    return $false
}

# 按 -MaxLogMB 轮转：超出则当前文件改名 .1/.2/...（保留最近 3 个）
function Invoke-LogRotation {
    param([string]$Path, [long]$MaxBytes)
    if ($MaxBytes -le 0) { return }
    try {
        $fi = [System.IO.FileInfo]::new($Path)
        if (-not $fi.Exists -or $fi.Length -lt $MaxBytes) { return }
        for ($i = 3; $i -ge 1; $i--) {
            $src = if ($i -eq 1) { $Path } else { "$Path.$($i - 1)" }
            $dst = "$Path.$i"
            if (Test-Path -LiteralPath $src) {
                if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue }
                Move-Item -LiteralPath $src -Destination $dst -Force -ErrorAction SilentlyContinue
            }
        }
    } catch { }
}

# 日志分级输出：控制台 + 落盘。文件写入前一律脱敏（禁止 ≥16 字符疑似密钥明文）。
# 日志分级路由（任务书 4.2 的 sink 路由表，实现必须完全照抄这张表）：
#   Level   | 控制台                    | *.log            | HTML 日志面板 | summary 计数
#   Fatal   | 是（stderr，红）          | 是               | 是，默认展开   | 是
#   Error   | 是（stderr）              | 是               | 是，默认展开   | 是
#   Warn    | 否（仅计数）              | 是               | 是，默认展开   | 是
#   Info    | 否                        | 是               | 是，默认折叠   | 否
#   Debug   | 否（仅 -Verbose 透传）    | 是（-LogVerbose） | 是，默认折叠   | 否
#
# 控制台错误用 $Host.UI.WriteErrorLine 而不是 Write-Error：后者在 pwsh 里会把一条
# 错误渲染成 6 行调用栈（含脚本行号与源码片段），直接违反 R-1 的"控制台只允许摘要行"。
function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Fatal','Error','Warn','Info','Debug')][string]$Level = 'Info',
        [string]$Scope = 'diag'
    )

    $state = $Script:LogState
    $rank = 20
    if ($Script:LogLevelRank.ContainsKey($Level)) { $rank = [int]$Script:LogLevelRank[$Level] }

    # ---- 快速分流：先判"这条日志到底会不会被任何 sink 接收" ----
    # 顺序纪律（性能）：脱敏是两轮正则 + 一次 entropy 判断，在 200 仓库的热路径上
    # 每条日志都跑一次会直接吃掉性能预算。因此先算目的地，只有真要输出才脱敏。
    $toConsole = ($Level -eq 'Fatal' -or $Level -eq 'Error')
    if ($Level -eq 'Debug' -and [bool]$VerbosePreference -ne $false -and $VerbosePreference -ne 'SilentlyContinue') { $toConsole = $true }
    $toFile = $false
    if ($null -ne $state -and $state.Enabled) {
        if ($Level -ne 'Debug' -or $state.LogVerbose) {
            if ($rank -ge $state.LevelRank) { $toFile = $true }
        }
    }
    if (-not $toConsole -and -not $toFile -and $null -eq $state) { return }

    # ---- 计数（不进日志正文，只累计；与 -Quiet 无关）----
    if ($null -ne $state) {
        switch ($Level) {
            'Fatal' { $state.FatalCount = [int]$state.FatalCount + 1; $state.ErrorCount = [int]$state.ErrorCount + 1 }
            'Error' { $state.ErrorCount = [int]$state.ErrorCount + 1 }
            'Warn'  { $state.WarnCount = [int]$state.WarnCount + 1 }
            'Info'  { $state.InfoCount = [int]$state.InfoCount + 1 }
            'Debug' { $state.DebugCount = [int]$state.DebugCount + 1 }
        }
    }

    # ---- 只在确有必要时脱敏（写入任何 sink 之前，仍然保证不漏）----
    $safe = $Message
    if ($toConsole -or $toFile) {
        try { $safe = Protect-UrlCredential -Url $safe } catch { }
        try { $safe = ConvertTo-MaskedText -Text $safe } catch { }
    }

    # ---- sink 1：控制台（Warn/Info 不上屏；Debug 只透传 -Verbose）----
    switch ($Level) {
        'Fatal' { try { $Host.UI.WriteErrorLine("[FATAL] $safe") } catch { Write-Host "[FATAL] $safe" } }
        'Error' { try { $Host.UI.WriteErrorLine("[ERROR] $safe") } catch { Write-Host "[ERROR] $safe" } }
        'Debug' { if ($toConsole) { Write-Verbose "[Debug][$Scope] $safe" } }
        default { }
    }

    if (-not $toFile) { return }

    # ---- sink 2：日志文件（Warn/Info 恒写；Debug 仅 -LogVerbose）----
    $iso = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
    $fileLine = "$iso [$Level] [$Scope] $safe"

    [System.Threading.Monitor]::Enter($state.Mutex)
    try {
        Invoke-LogRotation -Path $state.Path -MaxBytes $state.MaxBytes
        if (Write-LogFileLine -Path $state.Path -Line $fileLine) { $state.Written = [int]$state.Written + 1 }
        if ($Level -eq 'Fatal' -or $Level -eq 'Error') {
            if (Write-LogFileLine -Path $state.ErrorPath -Line $fileLine) { }
        }
    } finally {
        [System.Threading.Monitor]::Exit($state.Mutex)
    }
}

# ============================================================================
# G4 · 人面渲染桥（任务书第 5 节）
# ----------------------------------------------------------------------------
# dot-source 只注册函数，不执行；真正启动解释器的唯一位置是 Invoke-HtmlReport。
# 渲染器缺失时退化为一个返回 script-missing 的桩函数，保证审计/清理逻辑不受影响。
# ============================================================================
# 渲染桥路径：兼容两种布局
#   开发布局：<root>/Git-Repo-Health-Diagnostic.ps1 + <root>/render/
#   打包布局：<skill>/scripts/Git-Repo-Health-Diagnostic.ps1 + <skill>/render/
$script:RenderBridgePath = $null
foreach ($cand in @(
    (Join-Path (Join-Path $PSScriptRoot 'render') 'Invoke-HtmlReport.ps1'),
    (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'render') 'Invoke-HtmlReport.ps1')
)) {
    if (Test-Path -LiteralPath $cand -PathType Leaf) { $script:RenderBridgePath = $cand; break }
}
if ($null -eq $script:RenderBridgePath) {
    $script:RenderBridgePath = Join-Path (Join-Path $PSScriptRoot 'render') 'Invoke-HtmlReport.ps1'
}
if (Test-Path -LiteralPath $script:RenderBridgePath -PathType Leaf) {
    . $script:RenderBridgePath
} else {
    function Invoke-HtmlReport {
        param(
            [Parameter(Mandatory)][string]$ReportDir,
            [switch]$RequireHtml,
            [string]$Python,
            [switch]$LogVerbose,
            [int]$TimeoutSec = 60
        )
        return [pscustomobject]@{
            Status = 'skipped'; Reason = 'script-missing'
            ReasonDetail = "渲染桥缺失：$script:RenderBridgePath"
            Interpreter = $null; Version = $null; Engine = $null
            DurationMs = $null; Fingerprint = $null; Path = $null
        }
    }
}

# 从任意文本中抹掉 ≥16 字符的疑似密钥（日志 / 报告共用的最后一道闸）。
# 与 Protect-SecretValue 的区别：后者用于已知密钥值，本函数用于**整段自由文本**。
function ConvertTo-MaskedText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $result = $Text
    foreach ($rule in @($Script:SecretRules) + @($Script:SecretFileRules)) {
        try {
            $re = Get-SecretRuleRegex -Rule $rule -FileMode
            $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{
                param($m)
                $v = $m.Value
                if ($v.Length -le 10) { return '******' }
                return $v.Substring(0, 4) + '***' + $v.Substring($v.Length - 4)
            }
            $result = $re.Replace($result, $evaluator)
        } catch { }
    }
    return $result
}

# run 结束写一行摘要，供 agent 一眼判成（任务书 4.2）。
function Write-LogRunEnd {
    param(
        [int]$ExitCode,
        [int]$Repos = 0,
        [int]$Skipped = 0,
        [double]$ElapsedSec = 0
    )
    Write-Log -Message ("RUN_END exit={0} repos={1} skipped={2} elapsed={3}" -f $ExitCode, $Repos, $Skipped, [Math]::Round($ElapsedSec, 1)) -Level 'Info' -Scope 'export'
}

# 计算字符串的香农信息熵（仅统计字母数字字符），用于敏感信息误报抑制。
function Get-ShannonEntropy {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return 0.0 }
    $freq = @{}
    $n = 0
    foreach ($ch in $Text.ToCharArray()) {
        if (-not [char]::IsLetterOrDigit($ch)) { continue }
        $n++
        $k = [string]$ch
        if ($freq.ContainsKey($k)) { $freq[$k] = [int]$freq[$k] + 1 } else { $freq[$k] = 1 }
    }
    if ($n -eq 0) { return 0.0 }
    $entropy = 0.0
    foreach ($k in $freq.Keys) {
        $p = [double]$freq[$k] / $n
        if ($p -gt 0) { $entropy -= $p * [Math]::Log($p, 2) }
    }
    return [Math]::Round($entropy, 3)
}

# 测试单条敏感信息规则。命中且通过熵门槛/白名单则返回命中对象，否则 $null。
# 取（并缓存）编译后的正则：避免对每行 × 每条规则重复构造 Regex —— 这是 D7 的 CPU 热点。
# -FileMode：整文件扫描模式。把 `\s` 收紧为 `[^\S\r\n]`，确保单行规则不会跨行匹配。
function Get-SecretRuleRegex {
    param([Parameter(Mandatory)][hashtable]$Rule, [switch]$FileMode)
    $key = 'Regex'
    if ($FileMode) { $key = 'RegexFile' }
    $re = $null
    try { $re = $Rule[$key] } catch { }
    if ($null -eq $re) {
        $pattern = [string]$Rule.Pattern
        if ($FileMode) { $pattern = $pattern -replace '\\s', '[^\S\r\n]' }
        $re = [regex]::new($pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $Rule[$key] = $re
    }
    return $re
}

# 所有单行规则关键词的联合正则：一次匹配即判断“这个文件 / 这一行值不值得进规则循环”。
function Get-SecretUnionRegex {
    $cur = $null
    try { $cur = $Script:SecretUnionRegex } catch { }
    if ($null -eq $cur) {
        $set = @{}
        foreach ($rule in $Script:SecretRules) {
            if (-not $rule.Keywords) { continue }
            foreach ($kw in $rule.Keywords) {
                if ([string]::IsNullOrEmpty([string]$kw)) { continue }
                $set[[string]$kw] = $true
            }
        }
        $parts = @()
        foreach ($k in $set.Keys) { $parts += [regex]::Escape([string]$k) }
        $cur = [regex]::new('(' + ($parts -join '|') + ')', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $Script:SecretUnionRegex = $cur
    }
    return $cur
}

# 测试单条敏感信息规则。命中且通过熵门槛/白名单则返回命中对象，否则 $null。
function Test-SecretRule {
    param([string]$Text, [hashtable]$Rule)
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    # 超长行（压缩产物）只取前 8000 字符，避免灾难性回溯
    if ($Text.Length -gt 8000) { $Text = $Text.Substring(0, 8000) }

    # 关键词预筛：用 IndexOf 循环替代 `-like` 管道，降低每行固定开销
    if ($Rule.Keywords) {
        $hitKw = $false
        foreach ($kw in $Rule.Keywords) {
            if ($Text.IndexOf([string]$kw, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hitKw = $true; break }
        }
        if (-not $hitKw) { return $null }
    }
    # 结构性预筛（如 generic-api-key 必须出现 '=' 或 ':'），先挡住绝大多数普通代码行
    if ($Rule.ContainsKey('RequireAny')) {
        $need = [string]$Rule['RequireAny']
        $found = $false
        foreach ($ch in $need.ToCharArray()) {
            if ($Text.IndexOf($ch) -ge 0) { $found = $true; break }
        }
        if (-not $found) { return $null }
    }

    $re = Get-SecretRuleRegex -Rule $Rule
    $match = $re.Match($Text)
    if (-not $match.Success) { return $null }

    # 若规则含捕获组，则以捕获到的“密钥值”做熵判定；否则以整体匹配为准
    $value = $match.Value
    if ($match.Groups.Count -gt 1 -and $match.Groups[1].Success) { $value = $match.Groups[1].Value }

    if ($Rule.Entropy -gt 0) {
        $ent = Get-ShannonEntropy -Text $value
        if ($ent -lt $Rule.Entropy) { return $null }
    }
    foreach ($ap in $Script:SecretAllowPatterns) {
        if ($value -match $ap) { return $null }
    }
    return [pscustomobject]@{
        RuleId  = $Rule.Id
        Value   = $value
        Entropy = (Get-ShannonEntropy -Text $value)
    }
}

# 将参数数组拼接为原生命令行字符串（PS 5.1 / .NET Framework 无 ArgumentList 属性时使用）。
# 含空格或引号的参数用双引号包裹，并按 C 运行库规则转义内部引号与尾部反斜杠。
function ConvertTo-NativeArgString {
    param([Parameter(Mandatory)][string[]]$Args)
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $Args.Count; $i++) {
        $a = $Args[$i]
        if ($i -gt 0) { [void]$sb.Append(' ') }
        if ($a -match '[\s"]') {
            $escaped = $a -replace '(\\*)"', '$1$1"'
            $escaped = $escaped -replace '(\\*)$', '$1$1'
            [void]$sb.Append('"' + $escaped + '"')
        } else {
            [void]$sb.Append($a)
        }
    }
    return $sb.ToString()
}

# 终止整棵进程树（P0-3）：git 会派生 git-remote-https / ssh / git-lfs 等子进程，
# 只 Kill 父进程会留下孤儿（甚至挂着凭据窗口），故 taskkill /T /F 优先，Kill 兜底。
function Stop-ProcessTree {
    param([System.Diagnostics.Process]$Process)
    if ($null -eq $Process) { return }
    $alive = $true
    try { $alive = -not $Process.HasExited } catch { $alive = $false }
    if (-not $alive) { return }
    try {
        $tk = [System.Diagnostics.Process]::Start('taskkill', "/T /F /PID $($Process.Id)")
        if ($tk) { [void]$tk.WaitForExit(3000) }
    } catch { }
    try { $Process.Kill() } catch { }
    try { [void]$Process.WaitForExit(2000) } catch { }
}

# 调用 Git，带硬超时与输出并发排空（避免管道死锁）。
# 所有调用强制附加 --no-optional-locks；环境变量 GIT_OPTIONAL_LOCKS=0、GIT_TERMINAL_PROMPT=0。
# 全局 git 子进程槽位：限制“同时存活”的 git 进程数。
# 实测（4 核）：无限流时 4 个 worker × 6 条批命令 = 24 个并发进程，吞吐反而比单线程还差；
# 把并发 git 进程压到 ≈ 核数后，吞吐回到线性区间。
$Script:GitSemaphore = $null

# 调用 Git，带硬超时与输出并发排空（避免管道死锁）。
# 所有调用强制附加 --no-optional-locks（Git >= 2.15）与环境变量防污染/防挂起。
# 槽位令牌版：只有真正拿到槽位才需要释放，避免失败等待被过度释放。

function Get-GitSlot {
    param([int]$TimeoutMs = 60000)
    $sem = $null
    try { $sem = $Script:GitSemaphore } catch { $sem = $null }
    if ($null -eq $sem) { return $false }
    try { return $sem.Wait($TimeoutMs) } catch { return $false }
}

function Free-GitSlot {
    param([bool]$Acquired)
    if (-not $Acquired) { return }
    $sem = $null
    try { $sem = $Script:GitSemaphore } catch { $sem = $null }
    if ($null -ne $sem) {
        try { [void]$sem.Release() } catch { }
    }
}

# 调用 Git，带硬超时与输出并发排空（避免管道死锁）。
# 所有调用强制附加 --no-optional-locks（Git >= 2.15）与环境变量防污染/防挂起。
function Invoke-Git {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutSec = 20,
        [switch]$SkipLockInjection
    )
    $ErrorActionPreference = 'SilentlyContinue'

    # 统一注入只读与防污染配置：
    #  -c core.quotePath=false：避免非 ASCII 路径被转义成 \344... 导致 D7 漏扫（P0-10）
    #  --no-optional-locks：仅在 Git >= 2.15 时注入，老版本会 unknown option 硬失败（P0-1）
    $inject = @('-c', 'core.quotePath=false')
    if ($Script:GitSupportsNoOptionalLocks -and -not $SkipLockInjection) {
        $inject += '--no-optional-locks'
    }
    $fullArgs = $inject + $Arguments

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Script:GitExe
    $psi.WorkingDirectory = $RepoPath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true      # P0-2：切断控制台 stdin 继承，避免子进程永久阻塞
    $psi.CreateNoWindow = $true
    # 防污染 + 防挂起：关闭可选锁、交互式提示、凭据 GUI / askpass（P0-2）
    # 防污染 / 防挂起环境变量已在 Initialize-GitCapabilities 一次性写入进程环境，由子进程继承

    # 跨版本兼容：PS7(.NET Core) 使用 ArgumentList；PS5.1(.NET Framework) 无此属性
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        foreach ($a in $fullArgs) { [void]$psi.ArgumentList.Add($a) }
    } else {
        $psi.Arguments = ConvertTo-NativeArgString $fullArgs
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    $slot = Get-GitSlot
    try {
        try {
            [void]$proc.Start()
        } catch {
            return [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = $_.Exception.Message; TimedOut = $false; Success = $false }
        }

        # 立即关闭 stdin，避免子进程继承控制台输入而挂起（P0-2）
        try { $proc.StandardInput.Close() } catch { }

        # 关键：在等待退出前先异步读取两个流，否则输出填满管道缓冲区会导致死锁
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        $timedOut = $false
        if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
            $timedOut = $true
            Stop-ProcessTree -Process $proc
        }

        $stdout = ''
        $stderr = ''
        try { if ($outTask) { $stdout = $outTask.Result } } catch { }
        try { if ($errTask) { $stderr = $errTask.Result } } catch { }

        $exitCode = -1
        if ($proc.HasExited) { try { $exitCode = $proc.ExitCode } catch { } }
        try { $proc.Dispose() } catch { }

        return [pscustomobject]@{
            ExitCode = $exitCode
            StdOut   = $stdout
            StdErr   = $stderr
            TimedOut = $timedOut
            Success  = ($exitCode -eq 0 -and -not $timedOut)
        }
    } finally {
        Free-GitSlot -Acquired $slot
    }
}

# 调用 Git 并把 stdout 拆成行数组，附带成功/超时/退出码信息。
function Invoke-GitOut {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string[]]$GitArgs,
        [int]$TimeoutSec = 20
    )
    $r = Invoke-Git -RepoPath $RepoPath -Arguments $GitArgs -TimeoutSec $TimeoutSec

    # 归一化防御：Invoke-Git 理论上总返回带 StdOut/StdErr/ExitCode 的对象，
    # 但在并发 Runspace 或异常路径下可能返回数组/缺属性。这里统一取值，
    # 避免在 Set-StrictMode 下因访问缺失属性而抛错、导致整个维度失败。
    if ($r -is [array]) { $r = @($r | Select-Object -First 1) }
    if (-not $r) {
        $r = [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = ''; TimedOut = $false }
    }
    $stdout = ''
    if ($r.PSObject.Properties['StdOut']) { $stdout = [string]$r.StdOut }
    $stderr = ''
    if ($r.PSObject.Properties['StdErr']) { $stderr = [string]$r.StdErr }
    $exitCode = -1
    if ($r.PSObject.Properties['ExitCode']) { $exitCode = [int]$r.ExitCode }
    $timedOut = $false
    if ($r.PSObject.Properties['TimedOut']) { $timedOut = [bool]$r.TimedOut }

    $lines = @()
    if (-not [string]::IsNullOrEmpty($stdout)) {
        $lines = @($stdout -split "`r?`n" | Where-Object { $_ -ne '' })
    }
    return [pscustomobject]@{
        Ok       = ($exitCode -eq 0 -and -not $timedOut)
        TimedOut = $timedOut
        ExitCode = $exitCode
        Lines    = $lines
        StdErr   = $stderr
        StdOut   = $stdout
    }
}

# 流式读取 Git 输出（性能 7）：不把全量 stdout 灌进内存再 -split，
# 而是逐行回调，超过 MaxLines 或回调返回 $false 立即停止并终止进程树。
# 用于 cat-file --batch-all-objects / rev-list --objects --all / log -p 等百万行输出。
function Invoke-GitStream {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutSec = 20,
        [int]$MaxLines = 0,
        [scriptblock]$OnLine
    )
    $inject = @('-c', 'core.quotePath=false')
    if ($Script:GitSupportsNoOptionalLocks) { $inject += '--no-optional-locks' }
    $fullArgs = $inject + $Arguments

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Script:GitExe
    $psi.WorkingDirectory = $RepoPath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true
    # 防污染 / 防挂起环境变量已在 Initialize-GitCapabilities 一次性写入进程环境，由子进程继承
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        foreach ($a in $fullArgs) { [void]$psi.ArgumentList.Add($a) }
    } else {
        $psi.Arguments = ConvertTo-NativeArgString $fullArgs
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    $slot = Get-GitSlot
    try {
        try { [void]$proc.Start() } catch {
            return [pscustomobject]@{ Ok = $false; TimedOut = $false; ExitCode = -1; LineCount = 0; Stopped = 'StartFailed'; StdErr = $_.Exception.Message }
        }
        try { $proc.StandardInput.Close() } catch { }
        $errTask = $proc.StandardError.ReadToEndAsync()

        $state = [hashtable]::Synchronized(@{ TimedOut = $false; Lines = 0; Stopped = $null; Proc = $proc })
        $timer = $null
        try {
            $cb = [System.Threading.TimerCallback]{
                param($st)
                $st['TimedOut'] = $true
                $pp = $st['Proc']
                try {
                    $tk = [System.Diagnostics.Process]::Start('taskkill', "/T /F /PID $($pp.Id)")
                    if ($tk) { [void]$tk.WaitForExit(2000) }
                } catch { }
                try { $pp.Kill() } catch { }
            }
            $timer = New-Object System.Threading.Timer($cb, $state, ($TimeoutSec * 1000), [System.Threading.Timeout]::Infinite)
        } catch { }

        try {
            while ($true) {
                $line = $null
                try { $line = $proc.StandardOutput.ReadLine() } catch { break }
                if ($null -eq $line) { break }
                $state['Lines'] = [int]$state['Lines'] + 1
                if ($MaxLines -gt 0 -and [int]$state['Lines'] -gt $MaxLines) { $state['Stopped'] = 'MaxLines'; break }
                if ($OnLine) {
                    try {
                        $cont = & $OnLine $line
                        if ($cont -eq $false) { $state['Stopped'] = 'Callback'; break }
                    } catch { }
                }
            }
        } finally {
            if ($timer) { try { $timer.Dispose() } catch { } }
            if ([bool]$state['Stopped']) { Stop-ProcessTree -Process $proc }
            try { [void]$proc.WaitForExit(5000) } catch { }
        }

        $stderr = ''
        try { if ($errTask) { $stderr = $errTask.Result } } catch { }
        $exitCode = -1
        try { if ($proc.HasExited) { $exitCode = $proc.ExitCode } } catch { }
        try { $proc.Dispose() } catch { }
        $timedOut = [bool]$state['TimedOut']
        return [pscustomobject]@{
            Ok        = ((-not $timedOut) -and ($exitCode -eq 0))
            TimedOut  = $timedOut
            ExitCode  = $exitCode
            LineCount = [int]$state['Lines']
            Stopped   = $state['Stopped']
            StdErr    = $stderr
        }
    } finally {
        Free-GitSlot -Acquired $slot
    }
}

# 计算 Target 相对于 Base 的相对路径（兼容 PS 5.1，不依赖 .NET Core 的 GetRelativePath）
function Get-RelativePath {
    param([string]$Base, [string]$Target)
    $b = $Base.TrimEnd('\', '/')
    $t = $Target.TrimEnd('\', '/')
    if ($t.StartsWith($b, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $t.Substring($b.Length).TrimStart('\', '/')
    }
    return $t
}

# 并发批量调用 Git：一次把多个互不依赖的只读命令同时启动，再统一收结果。
# 目的：把 L1 每仓库 7 次串行子进程（~1.4s）压成 6 个并发（~0.3s），
# 这是“200 仓库 / 并发 4 ≤ 90s”门槛的关键项。
# 并发批量调用 Git：一次把多个互不依赖的只读命令同时启动，再统一收结果。
# 目的：把 L1 每仓库 6-7 次串行子进程压成一批并发；同时每个进程都占用一个全局槽位，
# 保证整套扫描同时存活的 git 进程数 ≈ 核数，不会把机器打爆。
# 并发批量调用 Git：把 L1 中互不依赖的只读命令一次性并发启动，再统一收结果。
# 槽位采用“有限等待 + 抢不到就跳过”：抢不到的命令不启动，调用方稍后回退到串行调用，
# 因此绝不会出现“启动阶段等槽位、槽位又要等收集阶段释放”的自我死锁。
function Invoke-GitBatch {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Commands,
        [int]$TimeoutSec = 20
    )
    $results = @{}
    $started = New-Object System.Collections.Generic.List[object]

    foreach ($name in $Commands.Keys) {
        $slot = Get-GitSlot -TimeoutMs 400
        if (-not $slot) { continue }

        $arguments = @($Commands[$name])
        $inject = @('-c', 'core.quotePath=false')
        if ($Script:GitSupportsNoOptionalLocks) { $inject += '--no-optional-locks' }
        $fullArgs = $inject + $arguments

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $Script:GitExe
        $psi.WorkingDirectory = $RepoPath
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        # 批处理里的命令全部是纯本地只读命令（log / status / for-each-ref / ls-files），
        # git 不会从 stdin 读取任何内容；不建 stdin 管道每次可省约 55ms（实测 118ms vs 173ms）。
        # 网络/认证类命令仍走 Invoke-Git / Invoke-GitStream，那里强制切断 stdin（P0-2 不变）。
        $psi.RedirectStandardInput = $false
        $psi.CreateNoWindow = $true
        # 防污染 / 防挂起环境变量已在 Initialize-GitCapabilities 一次性写入进程环境，由子进程继承
        if ($PSVersionTable.PSVersion.Major -ge 7) {
            foreach ($a in $fullArgs) { [void]$psi.ArgumentList.Add($a) }
        } else {
            $psi.Arguments = ConvertTo-NativeArgString $fullArgs
        }

        $proc = [System.Diagnostics.Process]::new()
        $proc.StartInfo = $psi
        try {
            [void]$proc.Start()
            if ($psi.RedirectStandardInput) { try { $proc.StandardInput.Close() } catch { } }
            $started.Add([pscustomobject]@{
                Name     = [string]$name
                Proc     = $proc
                Slot     = $slot
                OutTask  = $proc.StandardOutput.ReadToEndAsync()
                ErrTask  = $proc.StandardError.ReadToEndAsync()
            })
        } catch {
            Free-GitSlot -Acquired $slot
            $results[[string]$name] = [pscustomobject]@{
                Ok = $false; TimedOut = $false; ExitCode = -1; Lines = @(); StdErr = $_.Exception.Message; StdOut = ''
            }
        }
    }

    foreach ($j in $started) {
        try {
            $timedOut = $false
            if (-not $j.Proc.WaitForExit($TimeoutSec * 1000)) {
                $timedOut = $true
                Stop-ProcessTree -Process $j.Proc
            }
            $stdout = ''
            $stderr = ''
            try { if ($j.OutTask) { $stdout = $j.OutTask.Result } } catch { }
            try { if ($j.ErrTask) { $stderr = $j.ErrTask.Result } } catch { }
            $exitCode = -1
            try { if ($j.Proc.HasExited) { $exitCode = $j.Proc.ExitCode } } catch { }
            try { $j.Proc.Dispose() } catch { }

            $lines = @()
            if (-not [string]::IsNullOrEmpty($stdout)) {
                $lines = @($stdout -split "`r?`n" | Where-Object { $_ -ne '' })
            }
            $results[$j.Name] = [pscustomobject]@{
                Ok       = (($exitCode -eq 0) -and (-not $timedOut))
                TimedOut = $timedOut
                ExitCode = $exitCode
                Lines    = $lines
                StdErr   = $stderr
                StdOut   = $stdout
            }
        } finally {
            Free-GitSlot -Acquired ([bool]$j.Slot)
        }
    }
    return $results
}

# 取批量预取结果（不存在时返回 $null，调用方回退到单条 Invoke-GitOut）
function Get-GitBatchResult {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][string]$Name)
    try {
        if ($Repo.PSObject.Properties['GitBatch']) {
            $b = $Repo.GitBatch
            if ($null -ne $b -and $b.ContainsKey($Name)) { return $b[$Name] }
        }
    } catch { }
    return $null
}

# Bare 仓库判定（性能 4 + P1）：绝不对遍历到的每个目录都做 3 次 stat。
# 先用目录名收窄（`*.git` / `*.bare`，覆盖现实 99% 的裸库），再验三件套，
# 最后由 git rev-parse 复核，避免把“clone 到一半的目录”“损坏仓库”误判为 Bare。
function Test-BareRepo {
    param([string]$Path)
    try {
        $name = [System.IO.Path]::GetFileName($Path)
        if ([string]::IsNullOrEmpty($name)) { return $false }
        $isCandidate = $name.EndsWith('.git', [System.StringComparison]::OrdinalIgnoreCase) -or
                       $name.EndsWith('.bare', [System.StringComparison]::OrdinalIgnoreCase)
        if (-not $isCandidate) { return $false }

        $hasHead = Test-Path -LiteralPath (Join-Path $Path 'HEAD') -PathType Leaf
        if (-not $hasHead) { return $false }
        $hasObj  = Test-Path -LiteralPath (Join-Path $Path 'objects') -PathType Container
        $hasRefs = Test-Path -LiteralPath (Join-Path $Path 'refs') -PathType Container
        if (-not ($hasObj -and $hasRefs)) { return $false }

        $r = Invoke-GitOut -RepoPath $Path -GitArgs @('rev-parse', '--is-bare-repository') -TimeoutSec 10
        if ($r.Ok -and $r.Lines.Count -ge 1) { return ($r.Lines[0].Trim() -eq 'true') }
        # git 不可用 / 仓库损坏时退回三件套判定（保持原行为，但已按目录名收窄）
        return $true
    } catch { return $false }
}

# 读取文本文件内容；过大或疑似二进制（含 NUL）时返回 $null
function Get-TextFileContent {
    param([string]$Path, [int]$MaxBytes = 2MB)
    try {
        $fi = New-Object System.IO.FileInfo $Path
        if ($fi.Length -gt $MaxBytes) { return $null }
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $limit = [Math]::Min($bytes.Length, 8000)
        for ($i = 0; $i -lt $limit; $i++) { if ($bytes[$i] -eq 0) { return $null } }
        return [System.Text.Encoding]::UTF8.GetString($bytes)
    } catch { return $null }
}

# 转义 HTML 特殊字符
function ConvertTo-HtmlEscape {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return $Text.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
}

# 将字节数格式化为人类可读
function ConvertFrom-Bytes {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N2} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

# ============================================================================
# 2. 阶段 A：全盘仓库发现
# ============================================================================

# 枚举本地物理/逻辑磁盘根（DriveType=3）。排除光驱(4)、网络盘(5)等。
function Get-LocalDiskRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    try {
        $disks = Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType = 3' -ErrorAction Stop
        foreach ($d in $disks) {
            if ($d.DeviceID) { $roots.Add($d.DeviceID) }
        }
    } catch {
        Write-Log "CIM 枚举本地磁盘失败，回退到当前目录：$($_.Exception.Message)" 'Warn'
        $roots.Add((Get-Location).Path)
    }
    # 去重并排序，保证结果稳定
    $unique = @($roots | Sort-Object -Unique)
    return ,$unique
}

# 从单个根目录出发，栈式 DFS 发现所有 Git 仓库。
# 兼容：.git 目录（普通仓库）、.git 文件（Submodule / Worktree）、Bare 仓库。
# 遇到 Access Denied 静默捕获并记入跳过列表，绝不提权。
function Get-GitReposFromRoot {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][hashtable]$Config
    )
    $repos = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[object]
    $visited = @{}
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Root)
    $scanned = 0
    $truncated = $false
    $maxScan = [int]$Config.MaxScanDirs
    $showProgress = -not [bool]$Config.NoProgress

    # 全局限制并发 git 进程数 ≈ 核数（实测：无限流时 4 worker × 6 批命令会把 4 核打爆）
    if ($null -eq $Script:GitSemaphore) {
        $slots = [int]$Config.GitProcessSlots
        if ($slots -le 0) { $slots = [Math]::Max(8, [int]$MaxConcurrency * 6) }
        $Script:GitSemaphore = New-Object System.Threading.SemaphoreSlim($slots, $slots)
    }

    while ($stack.Count -gt 0) {
        if ($scanned -ge $maxScan) {
            $truncated = $true
            Write-Log "达到扫描目录上限 $maxScan，停止从 $Root 的遍历（报告将标注不完整）" 'Warn'
            break
        }
        $dir = $stack.Pop()
        if ($visited.ContainsKey($dir)) { continue }
        $visited[$dir] = $true
        $scanned++

        # 可观测性（性能 10）：遍历阶段定期刷新进度，避免“像卡死”
        if ($showProgress -and (($scanned % 2000) -eq 0)) {
            try {
                Write-Progress -Activity "发现仓库：$Root" -Status "已遍历 $scanned 个目录，当前 $dir" -PercentComplete -1
            } catch { }
        }

        # 枚举目录项；Access Denied 等异常静默捕获，绝不提权
        try {
            $entries = [System.IO.Directory]::EnumerateFileSystemEntries($dir)
        } catch [System.UnauthorizedAccessException] {
            $skipped.Add([pscustomobject]@{ Path = $dir; Reason = 'AccessDenied' })
            continue
        } catch {
            $skipped.Add([pscustomobject]@{ Path = $dir; Reason = $_.Exception.Message })
            continue
        }

        foreach ($entry in $entries) {
            $name = [System.IO.Path]::GetFileName($entry)

            # G1 红线：路径前缀排除（logs/、quarantine/、report/）。
            # 发现阶段就剪枝，而不是只在事后过滤仓库列表 —— 否则日志目录
            # 仍会被当作普通目录遍历，并出现在"已扫描目录"集合里。
            if ($Config.ExcludePrefixes -and @($Config.ExcludePrefixes).Count -gt 0) {
                $hitPrefix = $false
                foreach ($pfx in $Config.ExcludePrefixes) {
                    if ([string]::IsNullOrEmpty([string]$pfx)) { continue }
                    if ($entry.StartsWith([string]$pfx, [System.StringComparison]::OrdinalIgnoreCase)) { $hitPrefix = $true; break }
                }
                if ($hitPrefix) { continue }
            }

            # 优先识别 .git（目录或文件），再做排除判断，避免 .git 在 ExcludeDir 中时漏仓
            if ($name -eq '.git') {
                try {
                    $attr = [System.IO.File]::GetAttributes($entry)
                    $isDir = (($attr -band [System.IO.FileAttributes]::Directory) -ne 0)
                } catch { continue }

                $repoKind = 'Normal'
                $gitDirPath = $entry
                if (-not $isDir) {
                    # .git 文件：读取 gitdir: 指针，区分 Submodule / Worktree
                    try {
                        $content = Get-Content -LiteralPath $entry -TotalCount 1 -ErrorAction Stop
                        if ($content -match '^gitdir:\s*(.+)$') {
                            $pointer = $Matches[1].Trim()
                            if ($pointer -match '[\\/]worktrees[\\/]') { $repoKind = 'Worktree' }
                            elseif ($pointer -match '[\\/]modules[\\/]') { $repoKind = 'Submodule' }
                            else { $repoKind = 'SubmoduleOrWorktree' }
                            if ([System.IO.Path]::IsPathRooted($pointer)) { $gitDirPath = $pointer }
                            else { $gitDirPath = [System.IO.Path]::GetFullPath((Join-Path $dir $pointer)) }
                        }
                    } catch { }
                }
                $repos.Add([pscustomobject]@{
                    RepoRoot       = $dir
                    GitDir         = $gitDirPath
                    GitDirResolved = $gitDirPath
                    RepoKind       = $repoKind
                    Source         = $Root
                })
                continue
            }

            # 排除目录（默认黑名单在 Main 合并，可用 -NoDefaultExcludes 关闭）
            if ($Config.ExcludeDir -contains $name) { continue }

            # Bare 判定前置：只有目录名像裸库（*.git / *.bare）才付探测成本（性能 4）
            $lowerName = $name.ToLowerInvariant()
            $bareCandidate = $lowerName.EndsWith('.git') -or $lowerName.EndsWith('.bare')

            try {
                $attr = [System.IO.File]::GetAttributes($entry)
            } catch { continue }

            $isReparse = (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
            if ($isReparse -and -not $Config.FollowLinks) { continue }
            $isDir = (($attr -band [System.IO.FileAttributes]::Directory) -ne 0)
            if (-not $isDir) { continue }

            if ($bareCandidate -and (Test-BareRepo -Path $entry)) {
                $repos.Add([pscustomobject]@{
                    RepoRoot       = $entry
                    GitDir         = $entry
                    GitDirResolved = $entry
                    RepoKind       = 'Bare'
                    Source         = $Root
                })
                continue
            }

            if ($Config.MaxDepth -gt 0) {
                $rel = Get-RelativePath -Base $Root -Target $entry
                $depth = @($rel.Split([char[]]@('\\', '/'))).Count
                if ($depth -gt $Config.MaxDepth) { continue }
            }
            $stack.Push($entry)
        }
    }

    if ($showProgress) { try { Write-Progress -Activity "发现仓库：$Root" -Completed } catch { } }
    return [pscustomobject]@{ Repos = $repos; Skipped = $skipped; ScannedDirs = $scanned; Truncated = $truncated }
}

# 解析仓库的 git 目录绝对路径（兼容普通仓库、Submodule、Worktree、Bare）
function Resolve-GitDir {
    param([Parameter(Mandatory)][pscustomobject]$Repo)

    # 性能 1：解析结果缓存在 Repo 对象上，消灭每仓库 6~7 次重复 rev-parse --git-dir
    try {
        if ($Repo.PSObject.Properties['GitDirResolved']) {
            $cached = $Repo.GitDirResolved
            if (-not [string]::IsNullOrEmpty([string]$cached)) { return [string]$cached }
        }
    } catch { }

    $gitDir = $null
    $r = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('rev-parse', '--git-dir') -TimeoutSec 10
    if ($r.Ok -and $r.Lines.Count -ge 1) {
        $gd = [string]$r.Lines[0]
        $gd = $gd.Trim()
        if ([System.IO.Path]::IsPathRooted($gd)) { $gitDir = $gd }
        else { $gitDir = [System.IO.Path]::GetFullPath((Join-Path $Repo.RepoRoot $gd)) }
    } elseif ($Repo.RepoKind -eq 'Bare') {
        $gitDir = $Repo.RepoRoot
    } else {
        $gitDir = (Join-Path $Repo.RepoRoot '.git')
    }
    try { $Repo | Add-Member -NotePropertyName GitDirResolved -NotePropertyValue $gitDir -Force } catch { }
    return $gitDir
}

# 由可用性预检回填权威的 git 目录（Invoke-RepoDiagnosis 中唯一一次 rev-parse 的结果）
function Set-RepoGitDir {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [string]$GitDir)
    try { $Repo | Add-Member -NotePropertyName GitDirResolved -NotePropertyValue $GitDir -Force } catch { }
}

# ============================================================================
# 3. 阶段 B：单仓库诊断 —— L1 轻量维度（默认执行）
# ============================================================================

# 解析 git 的人类可读体积（如 "1.50 MiB"、"0 bytes"）为字节数
function ConvertFrom-GitHumanSize {
    param([string]$Text)
    $num = 0.0
    if ($Text -match '^([\d.]+)\s*(b|kb|mb|gb|tb|kib|mib|gib|tib)?$') {
        $num = [double]$Matches[1]
        switch ($Matches[2]) {
            'kb'  { $num *= 1KB } 'mb'  { $num *= 1MB } 'gb'  { $num *= 1GB } 'tb'  { $num *= 1TB }
            'kib' { $num *= 1KB } 'mib' { $num *= 1MB } 'gib' { $num *= 1GB } 'tib' { $num *= 1TB }
        }
    }
    return $num
}

# 建立“全字段、默认值 $null”的结果容器，保证 JSON 每行字段完全一致
function New-RepoResult {
    return [ordered]@{
        RepoPath = $null; RepoRoot = $null; GitDir = $null; RepoKind = $null
        RiskLevel = $null; RiskScore = 0
        DimensionsRun = $null; FromCache = $false; ElapsedMs = 0
        Skipped = $false; SkipReason = $null
        Errors = $null; Warnings = $null
        DimFailCount = 0; DimTotal = 0
        # D1 活跃/僵尸
        LastCommitUnix = $null; LastCommitDate = $null; DaysSinceLastCommit = $null; ActivityStatus = $null
        # D2 脏状态与 Stash
        DirtyStatus = $null; DirtyFileCount = 0; UntrackedCount = 0; StashCount = 0
        # D3 悬置与冗余分支（DanglingBranchCount = 上游已 gone；MergedBranchCount = 已合并未删除）
        BranchCount = 0; DanglingBranchCount = 0; DanglingBranches = $null; BranchesNoUpstream = $null
        MergedBranchCount = 0; MergedButNotDeleted = $null
        # D4 本地与远程同步
        SyncStatus = $null; BranchesAhead = 0; BranchesBehind = 0; SyncDetail = $null
        # D5 对象库完整性与体积
        LooseObjects = 0; InPack = 0; PackCount = 0; SizePackMB = 0; PrunePackable = 0; GarbageMB = 0; FsckStatus = $null; FsckIssues = $null
        # D6 历史大文件
        LargeBlobCount = 0; MaxBlobBytes = 0; TopLargeBlobs = $null
        # D7 敏感信息泄露
        SecretFindingCount = 0; SecretFindings = $null
        # D8 代码热点
        HotspotTopFiles = $null; HotspotScore = 0
        # D9 项目卫生
        HasReadme = $null; HasLicense = $null; HasGitignore = $null; HygieneScore = 0
        # D10 LFS 与子模块
        LFSTrackedCount = 0; LFSStatus = $null; LFSMissing = $null; SubmoduleCount = 0; SubmoduleIssues = $null
        # D11 游离 HEAD / 工作区拓扑
        Detached = $null; WorktreeCount = 0; Worktrees = $null
        # D12 浅克隆 / 部分克隆
        IsShallow = $null; IsPromisor = $null; PartialCloneFilter = $null; CloneCompleteness = $null
        # D13 replace-refs / grafts / commit-graph
        ReplaceRefCount = 0; HasGrafts = $null; HasCommitGraph = $null
        # D14 对象库 alternates
        HasAlternates = $null; AlternatesTarget = $null
        # D15 reflog 与 gc 状态
        ReflogCount = 0; GcAuto = $null; GcAutoDelta = $null; ReflogBloat = $null
        # D16 Hooks 异常
        HookCount = 0; HooksPath = $null; HookIssues = $null
        # D17 配置分层冲突
        ConfigLayerCount = 0; ConfigConflicts = $null
        # D18 远程 URL 卫生
        RemoteCount = 0; RemoteUrls = $null; RemoteUrlIssues = $null
        # D19 默认分支 / 远程 HEAD 漂移
        DefaultBranchDrift = $null; RemoteHeadTarget = $null
        # D20 标签卫生
        TagCount = 0; AnnotatedTagCount = 0; LightweightTagCount = 0
        # D21 LFS 指针完整性
        LFSPointerIssues = $null
        # D22 子模块游离/未初始化
        SubmoduleUninitialized = 0; SubmoduleDrifted = 0
        # D23 仓库配置密钥扫描
        ConfigSecretFindings = $null
        # D24 index.lock 残留
        IndexLockPresent = $null
    }
}

# 将某个维度的返回字典合并进结果容器（按 key 覆盖）。
# 注意：维度函数返回的是 [ordered]@{}（OrderedDictionary），并非 Hashtable，
# 因此类型契约必须用 IDictionary，否则 -is [hashtable] 恒为假、维度结果全部丢失。
function Merge-Dimension {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Result,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Dim
    )
    # 跳过 $null：L2 未计算的字段不得把 L1 已算好的值清空（P0-6）。
    # 容器类型统一用 IDictionary（OrderedDictionary / Hashtable 均可），
    # 绝不再声明 [hashtable] —— 那会触发值拷贝并让列序漂移。
    foreach ($k in $Dim.Keys) {
        $v = $Dim[$k]
        if ($null -eq $v) { continue }
        $Result[$k] = $v
    }
}

# ---- D1 活跃 / 僵尸判定 ----------------------------------------------------
# 依据：git log -1 --format=%ct（Unix 时间戳，规避时区解析报错）
# 一次 `git log -n N --format=%ct --name-only` 同时产出 D1 的最近提交时间与 D8 的热点统计：
# 把原来两个 log 子进程合成 1 个（性能 ROI 纯减法，语义不变）。
function Get-RepoLogFacts {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    try {
        if ($Repo.PSObject.Properties['LogFacts']) {
            $cached = $Repo.LogFacts
            if ($null -ne $cached) { return $cached }
        }
    } catch { }

    $n = [int]$Config.HotspotCommits
    if ($n -le 0) { $n = 200 }
    $facts = @{ Unix = $null; HotspotTop = $null; HotspotScore = 0; Ok = $false }
    $r = Get-GitBatchResult -Repo $Repo -Name 'log'
    if ($null -eq $r) { $r = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('log', '-n', [string]$n, '--format=%ct', '--name-only') -TimeoutSec $Config.TimeoutSec }
    if ($r.Ok -and $r.Lines.Count -ge 1) {
        $facts.Ok = $true
        $first = [string]$r.Lines[0]
        if ($first -match '^\d+$') { $facts.Unix = [long]$first }

        $freq = @{}
        foreach ($line in $r.Lines) {
            $t = ([string]$line).Trim()
            if ($t -eq '') { continue }
            if ($t -match '^\d+$') { continue }        # 提交头（%ct 时间戳）
            if ($freq.ContainsKey($t)) { $freq[$t] = [int]$freq[$t] + 1 } else { $freq[$t] = 1 }
        }
        if ($freq.Count -gt 0) {
            $top = @($freq.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 10 |
                     ForEach-Object { "$($_.Key)($($_.Value))" })
            $facts.HotspotTop = Limit-Text ($top -join '; ')
            $facts.HotspotScore = [int](($freq.Values | Measure-Object -Maximum).Maximum)
        }
    }
    try { $Repo | Add-Member -NotePropertyName LogFacts -NotePropertyValue $facts -Force } catch { }
    return $facts
}

# ---- D1 活跃 / 僵尸判定 ----------------------------------------------------
# 依据：git log -1 --format=%ct（Unix 时间戳，规避时区解析报错）
function Get-Dimension-Activity {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ LastCommitUnix = $null; LastCommitDate = $null; DaysSinceLastCommit = $null; ActivityStatus = 'Unknown' }
    $facts = Get-RepoLogFacts -Repo $Repo -Config $Config
    if ($null -ne $facts.Unix) {
        $ts = [long]$facts.Unix
        $out.LastCommitUnix = $ts
        try {
            $dt = [DateTimeOffset]::FromUnixTimeSeconds($ts).UtcDateTime
            $out.LastCommitDate = $dt.ToString('s')
            $days = [int]((([DateTime]::UtcNow) - $dt).TotalDays)
            $out.DaysSinceLastCommit = $days
            if ($days -ge $Config.ZombieDays) { $out.ActivityStatus = 'Zombie' }
            elseif ($days -ge $Config.StaleDays) { $out.ActivityStatus = 'Stale' }
            else { $out.ActivityStatus = 'Active' }
        } catch { $out.ActivityStatus = 'Active' }
    } else {
        $out.ActivityStatus = 'Empty'   # 无提交的空仓库
    }
    return $out
}

# ---- D2 工作区脏状态与 Stash ----------------------------------------------
# 依据：git status --porcelain；git stash list
# ---- D2 工作区脏状态与 Stash ----------------------------------------------
# 依据：git status --porcelain；stash 直接读 .git/logs/refs/stash（0 子进程）
# ---- D2 工作区脏状态与 Stash ----------------------------------------------
# 依据：git status --porcelain；stash 优先读 .git/logs/refs/stash（0 子进程），
# 缺失（reflog 被裁剪 / packed）时才回退到一次 `git stash list`。
function Get-Dimension-Dirty {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ DirtyStatus = 'Clean'; DirtyFileCount = 0; UntrackedCount = 0; StashCount = 0 }
    $st = Get-GitBatchResult -Repo $Repo -Name 'status'
    if ($null -eq $st) { $st = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('status', '--porcelain') -TimeoutSec $Config.TimeoutSec }
    if ($st.Ok) {
        $out.DirtyFileCount = $st.Lines.Count
        $out.UntrackedCount = @($st.Lines | Where-Object { ([string]$_) -like '??*' }).Count
        if ($out.DirtyFileCount -gt 0) { $out.DirtyStatus = 'Dirty' }
    } else {
        $out.DirtyStatus = 'Unknown'
    }

    $gitDir = Resolve-GitDir -Repo $Repo
    $counted = $false
    try {
        $stashLog = Join-Path $gitDir 'logs/refs/stash'
        if (Test-Path -LiteralPath $stashLog -PathType Leaf) {
            $txt = [System.IO.File]::ReadAllText($stashLog)
            $out.StashCount = @($txt -split "`n" | Where-Object { $_.Trim() -ne '' }).Count
            $counted = $true
        }
    } catch { }

    if (-not $counted) {
        # 有 stash 引用但 reflog 不可用时，才付一次子进程
        $hasStash = $false
        try {
            if (Test-Path -LiteralPath (Join-Path $gitDir 'refs/stash') -PathType Leaf) { $hasStash = $true }
            else {
                $packed = Join-Path $gitDir 'packed-refs'
                if (Test-Path -LiteralPath $packed -PathType Leaf) {
                    $hasStash = ([System.IO.File]::ReadAllText($packed)) -match 'refs/stash'
                }
            }
        } catch { }
        if ($hasStash) {
            $sl = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('stash', 'list') -TimeoutSec $Config.TimeoutSec
            if ($sl.Ok) { $out.StashCount = $sl.Lines.Count }
        }
    }
    return $out
}

# ---- D3 悬置与冗余分支 ----------------------------------------------------
# 依据：git branch -vv，匹配 ": gone]" 标记；无 "->" 者视为无上游
# ---- D3 + D4 合并：分支拓扑与同步（1 个子进程，语义正确）------------------
# P0-7：`git branch -vv` 输出里根本没有 `->`，用 `-notmatch '->'` 判无上游会让
#       几乎所有分支都算“无上游”，风险分布整体失真。
# 改用 for-each-ref 一次拿全：upstream:short 为空即无上游；upstream:track 给出
#       `[gone]` / `[ahead N, behind M]`，同时完成 D4 的领先/落后统计（性能 2）。
# ---- D3 + D4 + D20 合并：分支拓扑、同步与标签（1 个子进程）----------------
# P0-7：`git branch -vv` 输出里没有 `->`，用 `-notmatch '->'` 判无上游会让几乎所有
#       分支都算“无上游”。改用 for-each-ref：upstream:short 为空即无上游，
#       upstream:track 给出 `[gone]` / `[ahead N, behind M]`。
# 同时用同一份输出统计标签（objecttype=tag 为 annotated），D20 因此 0 子进程。
function Get-Dimension-BranchesSync {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{
        BranchCount         = 0
        DanglingBranchCount = 0
        DanglingBranches    = $null
        BranchesNoUpstream  = $null
        SyncStatus          = 'Unknown'
        BranchesAhead       = 0
        BranchesBehind      = 0
        SyncDetail          = $null
    }

    $fmt = '%(refname)|%(objecttype)|%(upstream:short)|%(upstream:track)'
    $r = Get-GitBatchResult -Repo $Repo -Name 'refs'
    if ($null -eq $r) { $r = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('for-each-ref', "--format=$fmt", 'refs/heads', 'refs/tags') -TimeoutSec $Config.TimeoutSec }
    if (-not $r.Ok) { return $out }

    $dangling = @()
    $noUp = @()
    $detail = @()
    $aheadTotal = 0
    $behindTotal = 0
    $withUpstream = 0
    $tagCount = 0
    $annotated = 0
    $lightweight = 0

    foreach ($line in $r.Lines) {
        $parts = ([string]$line) -split '\|', 4
        $fullName = [string]$parts[0]
        if ($fullName -match '^refs/tags/') {
            $tagCount++
            $objType = ''
            if ($parts.Count -ge 2) { $objType = [string]$parts[1] }
            if ($objType -eq 'tag') { $annotated++ } else { $lightweight++ }
            continue
        }

        $out.BranchCount++
        $name = $fullName -replace '^refs/heads/', ''
        $up = ''
        if ($parts.Count -ge 3) { $up = [string]$parts[2] }
        $track = ''
        if ($parts.Count -ge 4) { $track = [string]$parts[3] }

        if ([string]::IsNullOrEmpty($up)) { $noUp += $name; continue }
        $withUpstream++

        $isGone = $track -match 'gone'
        if ($isGone) { $dangling += $name }

        $ahead = 0
        $behind = 0
        if ($track -match 'ahead\s+(\d+)') { $ahead = [int]$Matches[1] }
        if ($track -match 'behind\s+(\d+)') { $behind = [int]$Matches[1] }
        $aheadTotal += $ahead
        $behindTotal += $behind
        if ($ahead -gt 0 -or $behind -gt 0 -or $isGone) {
            $detail += "$name($up) ahead=$ahead behind=$behind"
        }
    }

    $out.DanglingBranchCount = $dangling.Count
    if ($dangling.Count -gt 0) { $out.DanglingBranches = Limit-Text ($dangling -join '; ') }
    if ($noUp.Count -gt 0) { $out.BranchesNoUpstream = Limit-Text ($noUp -join '; ') }
    $out.BranchesAhead = $aheadTotal
    $out.BranchesBehind = $behindTotal

    if ($withUpstream -eq 0) {
        $out.SyncStatus = 'NoUpstream'
        $out.SyncDetail = '所有本地分支均未设置上游'
    } elseif ($aheadTotal -gt 0 -and $behindTotal -gt 0) {
        $out.SyncStatus = 'Diverged'
    } elseif ($aheadTotal -gt 0) {
        $out.SyncStatus = 'NeedsPush'
    } elseif ($behindTotal -gt 0) {
        $out.SyncStatus = 'NeedsPull'
    } else {
        $out.SyncStatus = 'InSync'
    }
    if ([string]::IsNullOrEmpty($out.SyncDetail)) {
        if ($detail.Count -gt 0) { $out.SyncDetail = Limit-Text (($detail | Select-Object -First 20) -join '; ') }
        else { $out.SyncDetail = "upstream=$withUpstream; all in sync" }
    }

    # 标签统计供 D20 复用（0 子进程）
    try {
        $Repo | Add-Member -NotePropertyName TagFacts -NotePropertyValue @{
            Count = $tagCount; Annotated = $annotated; Lightweight = $lightweight
        } -Force
    } catch { }
    return $out
}

# ---- D4 本地与远程同步（当前分支）-----------------------------------------
# 依据：git rev-parse --abbrev-ref --symbolic-full-name @{u}
#       git rev-list --left-right --count HEAD...@{u}  （左=领先，右=落后）
# ---- D5 对象库完整性与体积（轻量部分）-------------------------------------
# 依据：.git/objects 目录与 pack 索引（fsck 属 L2）
# 读取 pack 索引里的对象数（v2: fanout[255] 位于偏移 1028；v1: 首 4 字节）
function Get-PackObjectCount {
    param([Parameter(Mandatory)][string]$IdxPath)
    try {
        $fs = [System.IO.File]::Open($IdxPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $head = New-Object byte[] 8
            $n = $fs.Read($head, 0, 8)
            if ($n -lt 8) { return 0 }
            $magic = ([int]$head[0] -shl 24) -bor ([int]$head[1] -shl 16) -bor ([int]$head[2] -shl 8) -bor [int]$head[3]
            $b4 = New-Object byte[] 4
            if ($magic -eq 0xff744f63) {
                [void]$fs.Seek(1028, [System.IO.SeekOrigin]::Begin)
                if ($fs.Read($b4, 0, 4) -lt 4) { return 0 }
            } else {
                for ($i = 0; $i -lt 4; $i++) { $b4[$i] = $head[$i] }
            }
            return ([int]$b4[0] -shl 24) -bor ([int]$b4[1] -shl 16) -bor ([int]$b4[2] -shl 8) -bor [int]$b4[3]
        } finally { $fs.Dispose() }
    } catch { return 0 }
}

# ---- D5 对象库体积与松散对象 ---------------------------------------------
# 直接读 .git/objects 目录与 pack 索引（0 子进程），替代 `git count-objects -vH`：
#   PackCount / InPack / SizePackMB / LooseObjects 均为精确值；
#   garbage、prune-packable 属于 git 的启发式统计，L1 不计算（置 0）。
function Get-Dimension-Objects {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{
        LooseObjects = 0; InPack = 0; PackCount = 0; SizePackMB = 0
        PrunePackable = 0; GarbageMB = 0; FsckStatus = 'NotRun'; FsckIssues = $null
    }
    $gitDir = Resolve-GitDir -Repo $Repo
    $objDir = Join-Path $gitDir 'objects'
    if (-not (Test-Path -LiteralPath $objDir -PathType Container)) { return $out }

    $packDir = Join-Path $objDir 'pack'
    $sizeBytes = [long]0
    $inPack = [long]0
    $packCount = 0
    if (Test-Path -LiteralPath $packDir -PathType Container) {
        try {
            foreach ($f in [System.IO.Directory]::EnumerateFiles($packDir, '*.pack')) {
                $packCount++
                try { $sizeBytes += (New-Object System.IO.FileInfo $f).Length } catch { }
            }
            foreach ($f in [System.IO.Directory]::EnumerateFiles($packDir, '*.idx')) {
                try { $sizeBytes += (New-Object System.IO.FileInfo $f).Length } catch { }
                $inPack += [long](Get-PackObjectCount -IdxPath $f)
            }
        } catch { }
    }
    $out.PackCount = $packCount
    $out.InPack = $inPack

    $loose = 0
    try {
        foreach ($d in [System.IO.Directory]::EnumerateDirectories($objDir)) {
            $name = [System.IO.Path]::GetFileName($d)
            if ($name.Length -ne 2) { continue }
            if ($name -notmatch '^[0-9a-fA-F]{2}$') { continue }
            foreach ($f in [System.IO.Directory]::EnumerateFiles($d)) { $loose++ }
            if ($loose -ge 200000) { break }
        }
    } catch { }
    $out.LooseObjects = $loose
    $out.SizePackMB = [Math]::Round($sizeBytes / 1MB, 2)
    return $out
}

# ---- D7 敏感信息泄露（L1：工作区）----------------------------------------
# 依据：gitleaks 的 Rule{Regex, Entropy, Keywords} 结构 + 香农信息熵门槛
# ---- D7 敏感信息泄露（L1：工作区）----------------------------------------
# P0-5：报告里绝不出现密钥原值，一律 Protect-SecretValue 脱敏；
# P0-9：配额计数移到 continue 之前，二进制 / 超限文件同样占用配额；
# P1 ：ssh 私钥等多行规则对整文件匹配，单行只跑单行规则。
# ---- D7 敏感信息泄露（L1：工作区）----------------------------------------
# P0-5：报告里绝不出现密钥原值，一律 Protect-SecretValue 脱敏；
# P0-9：配额计数移到 continue 之前，二进制 / 超限文件同样占用配额；
# P1 ：ssh 私钥等多行规则对整文件匹配，单行只跑单行规则；
# 性能 8：文件级联合关键词预筛（1 次正则），命中文件才逐规则做整文件扫描，
#         彻底摆脱“每行 × 15 条规则”的 PowerShell 函数调用开销。
function Get-Dimension-SecretsWorktree {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ SecretFindingCount = 0; SecretFindings = $null }
    $files = Get-GitBatchResult -Repo $Repo -Name 'files'
    if ($null -eq $files) { $files = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('ls-files') -TimeoutSec $Config.TimeoutSec }
    if (-not $files.Ok) { return $out }

    $maxFiles = [int]$Config.SecretScanFiles
    $union = Get-SecretUnionRegex
    $findings = @()
    $scanned = 0

    foreach ($f in $files.Lines) {
        # 扩展名 / 第三方目录预筛，绝不读二进制与构建产物
        if (-not (Test-SecretScanCandidate -RelativePath $f)) { continue }
        if ($scanned -ge $maxFiles) { break }
        $scanned++

        $content = Get-TextFileContent -Path (Join-Path $Repo.RepoRoot $f)
        if (-not $content) { continue }

        # 文件级预筛：不含任何关键词的文件，一次正则即出局
        if (-not $union.IsMatch($content)) { continue }

        # 多行强特征（私钥块）整文件一次性匹配
        foreach ($frule in $Script:SecretFileRules) {
            if (Test-SecretFileRule -Text $content -Rule $frule) {
                $findings += [pscustomobject]@{ Rule = $frule.Id; Value = '(private-key-block)'; Location = $f }
            }
        }

        foreach ($rule in $Script:SecretRules) {
            if ($findings.Count -ge 200) { break }
            # 结构性强特征预筛：如 generic-api-key 必须出现 '=' 或 ':'
            if ($rule.ContainsKey('RequireAny')) {
                $need = [string]$rule['RequireAny']
                $has = $false
                foreach ($ch in $need.ToCharArray()) {
                    if ($content.IndexOf($ch) -ge 0) { $has = $true; break }
                }
                if (-not $has) { continue }
            }
            # 关键词在整文件里都不出现则跳过该规则
            if ($rule.Keywords) {
                $hitKw = $false
                foreach ($kw in $rule.Keywords) {
                    if ($content.IndexOf([string]$kw, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hitKw = $true; break }
                }
                if (-not $hitKw) { continue }
            }

            $re = Get-SecretRuleRegex -Rule $rule -FileMode
            $ms = $re.Matches($content)
            if ($ms.Count -eq 0) { continue }

            $matched = $null
            foreach ($m in $ms) {
                $value = $m.Value
                if ($m.Groups.Count -gt 1 -and $m.Groups[1].Success) { $value = $m.Groups[1].Value }
                if ($rule.Entropy -gt 0) {
                    if ((Get-ShannonEntropy -Text $value) -lt $rule.Entropy) { continue }
                }
                $allow = $false
                foreach ($ap in $Script:SecretAllowPatterns) {
                    if ($value -match $ap) { $allow = $true; break }
                }
                if ($allow) { continue }
                $matched = $value
                break
            }
            if ($null -ne $matched) {
                $findings += [pscustomobject]@{ Rule = $rule.Id; Value = $matched; Location = $f }
            }
        }
        if ($findings.Count -ge 200) { break }
    }

    $out.SecretFindingCount = $findings.Count
    if ($findings.Count -gt 0) {
        $texts = @()
        foreach ($fd in ($findings | Select-Object -First 20)) {
            $masked = Protect-SecretValue -Value ([string]$fd.Value)
            $texts += "$($fd.Rule)=$masked@$($fd.Location)"
        }
        $out.SecretFindings = Limit-Text ($texts -join '; ')
    }
    return $out
}

# ---- D8 代码热点 ----------------------------------------------------------
# 依据：git log --format=oneline --name-only -n N，哈希表统计文件频次
# ---- D8 代码热点 ----------------------------------------------------------
# 复用 Get-RepoLogFacts（与 D1 共用同一次 git log，0 额外子进程）
function Get-Dimension-Hotspot {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ HotspotTopFiles = $null; HotspotScore = 0 }
    $facts = Get-RepoLogFacts -Repo $Repo -Config $Config
    if ($null -ne $facts.HotspotTop) { $out.HotspotTopFiles = [string]$facts.HotspotTop }
    $out.HotspotScore = [int]$facts.HotspotScore
    return $out
}

# ---- D9 项目卫生与规范 ----------------------------------------------------
function Get-Dimension-Hygiene {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $hasReadme = $false; $hasLicense = $false; $hasGitignore = $false
    try {
        $entries = [System.IO.Directory]::GetFiles($Repo.RepoRoot)
    } catch { $entries = @() }
    foreach ($f in $entries) {
        $n = ([System.IO.Path]::GetFileName($f)).ToLower()
        if ($n -like 'readme*') { $hasReadme = $true }
        if ($n -like 'license*' -or $n -like 'licence*' -or $n -eq 'copying') { $hasLicense = $true }
        if ($n -eq '.gitignore') { $hasGitignore = $true }
    }
    $score = 0
    if ($hasReadme)   { $score += 1 }
    if ($hasLicense)  { $score += 1 }
    if ($hasGitignore) { $score += 1 }
    return [ordered]@{ HasReadme = $hasReadme; HasLicense = $hasLicense; HasGitignore = $hasGitignore; HygieneScore = $score }
}

# ---- D10 LFS 与子模块（L1 部分）-------------------------------------------
# 依据：.gitattributes 的 filter=lfs；git submodule status --recursive
# ---- D10 LFS 与子模块（L1 部分）-------------------------------------------
# LFS：解析 .gitattributes 的 filter=lfs（纯文件读取）
# 子模块：没有 .gitmodules 就直接判定“无子模块”，不启动 git 子进程（性能减法）
function Get-Dimension-LfsSubmodule {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{
        LFSTrackedCount = 0; LFSStatus = 'None'; LFSMissing = $null
        SubmoduleCount = 0; SubmoduleIssues = $null
        SubmoduleUninitialized = 0; SubmoduleDrifted = 0
    }

    $attrPath = Join-Path $Repo.RepoRoot '.gitattributes'
    if (Test-Path -LiteralPath $attrPath -PathType Leaf) {
        $content = Get-TextFileContent -Path $attrPath
        if ($content) {
            $lfsLines = @($content -split "`r?`n" | Where-Object { $_ -match 'filter=lfs' })
            $out.LFSTrackedCount = $lfsLines.Count
            if ($lfsLines.Count -gt 0) { $out.LFSStatus = 'Tracked' }
        }
    }

    $modulesFile = Join-Path $Repo.RepoRoot '.gitmodules'
    if (-not (Test-Path -LiteralPath $modulesFile -PathType Leaf)) { return $out }

    $sm = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('submodule', 'status', '--recursive') -TimeoutSec $Config.TimeoutSec
    if ($sm.Ok) {
        $issues = @()
        foreach ($line in $sm.Lines) {
            $t = [string]$line
            $out.SubmoduleCount++
            if ($t -match '^-') { $out.SubmoduleUninitialized++; $issues += $t.Trim() }
            elseif ($t -match '^\+') { $out.SubmoduleDrifted++; $issues += $t.Trim() }
            elseif ($t -match '^U') { $issues += $t.Trim() }
        }
        if ($issues.Count -gt 0) { $out.SubmoduleIssues = Limit-Text ((@($issues | Select-Object -First 10)) -join '; ') }
    }
    return $out
}

# ---- D11 游离 HEAD / 工作区拓扑 ------------------------------------------
# 依据：git symbolic-ref -q HEAD（非 0 退出即游离）；git worktree list --porcelain
# ---- D11 游离 HEAD / 工作区拓扑 ------------------------------------------
# HEAD 直接读文件（0 子进程）；只有存在 .git/worktrees 时才调用 git worktree list。
function Get-Dimension-Topology {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ Detached = $null; WorktreeCount = 0; Worktrees = $null }
    $gitDir = Resolve-GitDir -Repo $Repo

    $out.Detached = $false
    try {
        $headFile = Join-Path $gitDir 'HEAD'
        if (Test-Path -LiteralPath $headFile -PathType Leaf) {
            $headText = ([System.IO.File]::ReadAllText($headFile)).Trim()
            $out.Detached = -not ($headText -match '^ref:\s')
        }
    } catch { }

    $wtRoot = Join-Path $gitDir 'worktrees'
    if (-not (Test-Path -LiteralPath $wtRoot -PathType Container)) {
        $out.WorktreeCount = 1
        $out.Worktrees = Limit-Text $Repo.RepoRoot
        return $out
    }

    $wt = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('worktree', 'list', '--porcelain') -TimeoutSec $Config.TimeoutSec
    if ($wt.Ok) {
        $worktrees = @()
        foreach ($line in $wt.Lines) {
            if ([string]$line -match '^worktree (.+)$') { $worktrees += $Matches[1] }
        }
        $out.WorktreeCount = $worktrees.Count
        if ($worktrees.Count -gt 0) { $out.Worktrees = Limit-Text ($worktrees -join '; ') }
    }
    return $out
}

# ---- D12 浅克隆 / 部分克隆（promisor）------------------------------------
# 一次性拉取仓库有效配置（性能 3）：D12/D15/D16/D17 共用同一份 `config --list --show-origin`，
# 把原来 4+ 次 git config 子进程压成 1 次。结果缓存在 Repo 对象上，L1 内多维度共享。
# ---------------------------------------------------------------------------
# 配置读取（性能 3 的第二步）：不再为每个仓库跑 `git config --list`，
# 而是“全局配置读一次 + 每个仓库只解析 .git/config 文件”（0 子进程）。
# 这样 D12/D15/D16/D17/D18 仍然拿到完整的分层信息，同时每仓库少一个进程。
# ---------------------------------------------------------------------------
$Script:GlobalConfigCache = $null

# 解析 git config 文本：支持 [section] / [section "sub"] / key = value / 注释。
function ConvertFrom-GitConfigText {
    param([string]$Text)
    $map = @{}
    if ([string]::IsNullOrEmpty($Text)) { return $map }
    $section = ''
    foreach ($raw in ($Text -split "`r?`n")) {
        $line = $raw.Trim()
        if ($line -eq '') { continue }
        if ($line.StartsWith('#') -or $line.StartsWith(';')) { continue }
        if ($line -match '^\[\s*([^\]]+?)\s*\]') {
            $section = [string]$Matches[1]
            if ($section -match '^(\S+)\s+"(.+)"$') { $section = "$($Matches[1]).$($Matches[2])" }
            $section = $section.ToLowerInvariant()
            continue
        }
        if ($line -match '^([A-Za-z0-9_.\-]+)\s*=\s*(.*)$') {
            $key = ($section + '.' + $Matches[1]).ToLowerInvariant()
            $val = [string]$Matches[2]
            if ($val.Length -ge 2 -and $val.StartsWith('"') -and $val.EndsWith('"')) {
                $val = $val.Substring(1, $val.Length - 2)
            }
            $map[$key] = $val.Trim()
        }
    }
    return $map
}

# 全局（system + global）配置：每个进程只取一次
function Get-GitGlobalConfigMap {
    param([hashtable]$Config)
    $cur = $null
    try { $cur = $Script:GlobalConfigCache } catch { $cur = $null }
    if ($null -ne $cur) { return $cur }

    $cache = @{ Values = @{}; Origins = @{}; Ok = $false }
    $neutral = $env:TEMP
    if ([string]::IsNullOrEmpty($neutral)) { $neutral = [System.IO.Path]::GetTempPath() }
    $r = Invoke-GitOut -RepoPath $neutral -GitArgs @('config', '--list', '--show-origin') -TimeoutSec 15
    if ($r.Ok) {
        $cache.Ok = $true
        foreach ($line in $r.Lines) {
            $parts = ([string]$line) -split "`t", 2
            if ($parts.Count -lt 2) { continue }
            $origin = [string]$parts[0]
            $kv = [string]$parts[1]
            $eq = $kv.IndexOf('=')
            if ($eq -lt 0) { continue }
            $key = $kv.Substring(0, $eq).ToLowerInvariant()
            $val = $kv.Substring($eq + 1)
            $cache.Values[$key] = $val
            $cache.Origins[$key] = @($origin)
        }
    }
    $Script:GlobalConfigCache = $cache
    return $cache
}

# 一次性拉取仓库有效配置：全局（缓存）+ 本地 .git/config 覆盖（零子进程）。
function Get-RepoConfigMap {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    try {
        if ($Repo.PSObject.Properties['ConfigMap']) {
            $cached = $Repo.ConfigMap
            if ($null -ne $cached) { return $cached }
        }
    } catch { }

    $wrapper = @{ Values = @{}; Origins = @{}; Ok = $false }

    $global = Get-GitGlobalConfigMap -Config $Config
    if ($global.Ok) {
        $wrapper.Ok = $true
        foreach ($k in $global.Values.Keys) {
            $wrapper.Values[$k] = $global.Values[$k]
            $wrapper.Origins[$k] = @($global.Origins[$k])
        }
    }

    $gitDir = Resolve-GitDir -Repo $Repo
    $cfgPath = Join-Path $gitDir 'config'
    if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
        $wrapper.Ok = $true
        try {
            $local = ConvertFrom-GitConfigText -Text ([System.IO.File]::ReadAllText($cfgPath))
            foreach ($k in $local.Keys) {
                $wrapper.Values[$k] = $local[$k]
                if ($wrapper.Origins.ContainsKey($k)) { $wrapper.Origins[$k] = @($wrapper.Origins[$k]) + 'file:local' }
                else { $wrapper.Origins[$k] = @('file:local') }
            }
        } catch { }
    }

    try { $Repo | Add-Member -NotePropertyName ConfigMap -NotePropertyValue $wrapper -Force } catch { }
    return $wrapper
}

# ---- D12 浅克隆 / 部分克隆（promisor）------------------------------------
# 浅克隆直接探测 .git/shallow（0 子进程）；promisor / filter 复用一次性配置映射。
function Get-Dimension-CloneCompleteness {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ IsShallow = $null; IsPromisor = $null; PartialCloneFilter = $null; CloneCompleteness = 'Full' }

    $gitDir = Resolve-GitDir -Repo $Repo
    $out.IsShallow = Test-Path -LiteralPath (Join-Path $gitDir 'shallow') -PathType Leaf -ErrorAction SilentlyContinue

    $cm = Get-RepoConfigMap -Repo $Repo -Config $Config
    $promisor = $false
    $filter = $null
    if ($cm.Ok) {
        foreach ($k in $cm.Values.Keys) {
            if ($k -match '^remote\..+\.promisor$' -and [string]$cm.Values[$k] -eq 'true') { $promisor = $true }
            if ($k -match '^remote\..+\.partialclonefilter$') { $filter = [string]$cm.Values[$k] }
        }
    }
    $out.IsPromisor = $promisor
    $out.PartialCloneFilter = $filter
    if ($out.IsShallow) { $out.CloneCompleteness = 'Shallow' }
    elseif ($out.IsPromisor) { $out.CloneCompleteness = 'Partial' }
    return $out
}

# ---- D13 replace-refs / grafts / commit-graph -----------------------------
# 性能：`git replace -l` 等价于列出 refs/replace/*（松散 ref + packed-refs 两处），
# 直接读文件即可，省掉每仓库一个 git 子进程（Windows 上单次进程创建 ≈ 100-300ms）。
function Get-ReplaceRefCount {
    param([Parameter(Mandatory)][string]$GitDir)
    $count = 0
    try {
        $dir = Join-Path $GitDir 'refs/replace'
        if (Test-Path -LiteralPath $dir -PathType Container) {
            $count += @([System.IO.Directory]::GetFiles($dir, '*', [System.IO.SearchOption]::AllDirectories)).Count
        }
    } catch { }
    try {
        $packed = Join-Path $GitDir 'packed-refs'
        if (Test-Path -LiteralPath $packed -PathType Leaf) {
            foreach ($line in [System.IO.File]::ReadAllLines($packed)) {
                if ($line -notmatch '^[#^]' -and $line.Contains(' refs/replace/')) { $count++ }
            }
        }
    } catch { }
    return $count
}

function Get-Dimension-Reachability {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ ReplaceRefCount = 0; HasGrafts = $null; HasCommitGraph = $null }
    $gitDir = Resolve-GitDir -Repo $Repo
    $out.ReplaceRefCount = Get-ReplaceRefCount -GitDir $gitDir
    $out.HasGrafts = (Test-Path -LiteralPath (Join-Path $gitDir 'info\grafts') -PathType Leaf -ErrorAction SilentlyContinue) -or
                     (Test-Path -LiteralPath (Join-Path $gitDir 'objects\info\grafts') -PathType Leaf -ErrorAction SilentlyContinue)
    $out.HasCommitGraph = Test-Path -LiteralPath (Join-Path $gitDir 'objects\info\commit-graph') -PathType Leaf -ErrorAction SilentlyContinue
    return $out
}

# ---- D14 对象库 alternates ------------------------------------------------
function Get-Dimension-ObjectStore {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ HasAlternates = $null; AlternatesTarget = $null }
    $gitDir = Resolve-GitDir -Repo $Repo
    $altPath = Join-Path $gitDir 'objects\info\alternates'
    if (Test-Path -LiteralPath $altPath -PathType Leaf) {
        $out.HasAlternates = $true
        $out.AlternatesTarget = (@(Get-Content -LiteralPath $altPath -TotalCount 5 -ErrorAction SilentlyContinue) -join '; ')
    } else { $out.HasAlternates = $false }
    return $out
}

# ---- D15 reflog 与 gc 状态 ------------------------------------------------
# reflog 计数直接读 .git/logs/HEAD（0 子进程）；gc 参数复用一次性配置映射。
function Get-Dimension-ReflogGc {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ ReflogCount = 0; GcAuto = $null; GcAutoDelta = $null; ReflogBloat = $null }

    $gitDir = Resolve-GitDir -Repo $Repo
    try {
        $logHead = Join-Path $gitDir 'logs/HEAD'
        if (Test-Path -LiteralPath $logHead -PathType Leaf) {
            $txt = [System.IO.File]::ReadAllText($logHead)
            $out.ReflogCount = @($txt -split "`n" | Where-Object { $_.Trim() -ne '' }).Count
        }
    } catch { }

    $cm = Get-RepoConfigMap -Repo $Repo -Config $Config
    if ($cm.Ok) {
        if ($cm.Values.ContainsKey('gc.auto')) { $out.GcAuto = [string]$cm.Values['gc.auto'] }
        if ($cm.Values.ContainsKey('gc.autodelta')) { $out.GcAutoDelta = [string]$cm.Values['gc.autodelta'] }
    }
    if ([int]$out.ReflogCount -ge 1000) { $out.ReflogBloat = 'Yes' }
    return $out
}

# ---- D16 Hooks 异常挂载 ---------------------------------------------------
function Get-Dimension-Hooks {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ HookCount = 0; HooksPath = $null; HookIssues = $null }

    $cm = Get-RepoConfigMap -Repo $Repo -Config $Config
    $hooksPath = $null
    if ($cm.Ok -and $cm.Values.ContainsKey('core.hooksPath')) { $hooksPath = [string]$cm.Values['core.hooksPath'] }
    $out.HooksPath = $hooksPath

    $hooksDir = $null
    if (-not [string]::IsNullOrEmpty($hooksPath)) {
        if ([System.IO.Path]::IsPathRooted($hooksPath)) { $hooksDir = $hooksPath }
        else { $hooksDir = Join-Path $Repo.RepoRoot $hooksPath }
    }
    if ([string]::IsNullOrEmpty($hooksDir) -or -not (Test-Path -LiteralPath $hooksDir -PathType Container)) {
        $gitDir = Resolve-GitDir -Repo $Repo
        $hooksDir = Join-Path $gitDir 'hooks'
    }

    $custom = @()
    if (Test-Path -LiteralPath $hooksDir -PathType Container) {
        try {
            $custom = @([System.IO.Directory]::GetFiles($hooksDir) |
                Where-Object { -not (([System.IO.Path]::GetFileName($_)) -like '*.sample') })
        } catch { }
    }
    $out.HookCount = $custom.Count
    if ($custom.Count -ge 3) {
        $out.HookIssues = Limit-Text ((@($custom | ForEach-Object { [System.IO.Path]::GetFileName($_) })) -join '; ')
    }
    return $out
}

# ---- D17 配置分层与冲突 ---------------------------------------------------
# 依据：git config --list --show-origin，同一 key 出现多个来源即冲突
# ---- D17 配置分层与冲突 ---------------------------------------------------
# 复用一次 `config --list --show-origin`（性能 3）：
#   ConfigLayerCount = 实际生效的配置来源层数（system/global/local/...）
#   ConfigConflicts  = 同一 key 在多个来源中被覆盖的键名
function Get-Dimension-Config {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ ConfigLayerCount = 0; ConfigConflicts = $null }
    $cm = Get-RepoConfigMap -Repo $Repo -Config $Config
    if (-not $cm.Ok) { return $out }

    $layers = @{}
    $conflicts = @()
    foreach ($k in $cm.Origins.Keys) {
        foreach ($origin in $cm.Origins[$k]) { $layers[$origin] = $true }
        if ($cm.Origins[$k].Count -gt 1) { $conflicts += $k }
    }
    $out.ConfigLayerCount = $layers.Count
    if ($conflicts.Count -gt 0) {
        $out.ConfigConflicts = Limit-Text ((@($conflicts | Sort-Object) | Select-Object -First 30) -join '; ')
    }
    return $out
}

# ---- D18 远程 URL 卫生 ----------------------------------------------------
# 只把真正的安全问题当问题：内联凭据。HTTPS 属 GitHub 官方推荐方式，
# 不再当作缺陷（P2 噪音消除）。
# ---- D18 远程 URL 卫生 ----------------------------------------------------
# 复用一次性配置映射（remote.<name>.url），0 子进程。
# 只把真正的安全问题当问题：内联凭据。HTTPS 属 GitHub 官方推荐方式，不再当缺陷（P2）。
function Get-Dimension-Remotes {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ RemoteCount = 0; RemoteUrls = $null; RemoteUrlIssues = $null }

    $cm = Get-RepoConfigMap -Repo $Repo -Config $Config
    if ($cm.Ok) {
        $urls = @()
        $issues = @()
        foreach ($k in $cm.Values.Keys) {
            if ($k -notmatch '^remote\.(.+)\.url$') { continue }
            $name = $Matches[1]
            $url = [string]$cm.Values[$k]
            $urls += "$name=$(Protect-UrlCredential -Url $url)"
            if ($url -match '://[^/\\]+:[^/\\@]+@') { $issues += "$name 内联凭据" }
        }
        $out.RemoteCount = $urls.Count
        if ($urls.Count -gt 0) { $out.RemoteUrls = Limit-Text ($urls -join '; ') }
        if ($issues.Count -gt 0) { $out.RemoteUrlIssues = Limit-Text ($issues -join '; ') }
        return $out
    }

    # 配置读取失败时回退到 git remote -v
    $r = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('remote', '-v') -TimeoutSec $Config.TimeoutSec
    if (-not $r.Ok) { return $out }
    $urls = @()
    $issues = @()
    $seen = @{}
    foreach ($line in $r.Lines) {
        $parts = ([string]$line) -split '\s+', 3
        if ($parts.Count -lt 2) { continue }
        $name = [string]$parts[0]
        $url = [string]$parts[1]
        if ($seen.ContainsKey($name)) { continue }
        $seen[$name] = $false
        $urls += "$name=$(Protect-UrlCredential -Url $url)"
        if ($url -match '://[^/\\]+:[^/\\@]+@') { $issues += "$name 内联凭据" }
    }
    $out.RemoteCount = $urls.Count
    if ($urls.Count -gt 0) { $out.RemoteUrls = Limit-Text ($urls -join '; ') }
    if ($issues.Count -gt 0) { $out.RemoteUrlIssues = Limit-Text ($issues -join '; ') }
    return $out
}

# ---- D19 默认分支 / 远程 HEAD 漂移 ---------------------------------------
# P0-4：ls-remote 是网络 + 认证握手，绝不能在 L1 默认执行。
# 默认关闭（DefaultBranchDrift=NotChecked），需 -CheckRemoteHead 显式开启，
# 且使用独立 -RemoteTimeoutSec，不复用 TimeoutSec。
# ---- D19 默认分支 / 远程 HEAD 漂移 ---------------------------------------
# P0-4：ls-remote 是网络 + 认证握手，绝不能在 L1 默认执行。
# 本地 origin/HEAD 直接读 .git/refs/remotes/origin/HEAD（0 子进程）；
# 远程比对需 -CheckRemoteHead 显式开启，并使用独立 -RemoteTimeoutSec。
function Get-Dimension-DefaultBranch {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ DefaultBranchDrift = 'NotChecked'; RemoteHeadTarget = $null }

    $gitDir = Resolve-GitDir -Repo $Repo
    try {
        $p = Join-Path $gitDir 'refs/remotes/origin/HEAD'
        if (Test-Path -LiteralPath $p -PathType Leaf) {
            $txt = ([System.IO.File]::ReadAllText($p)).Trim()
            if ($txt -match '^ref:\s*(.+)$') { $out.RemoteHeadTarget = $Matches[1].Trim() }
        }
    } catch { }

    if (-not [bool]$Config.CheckRemoteHead) { return $out }
    if ([string]::IsNullOrEmpty($out.RemoteHeadTarget)) { $out.DefaultBranchDrift = 'NoRemoteHead'; return $out }

    $ls = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('ls-remote', '--symref', 'origin', 'HEAD') -TimeoutSec $Config.RemoteTimeoutSec
    if ($ls.TimedOut) { $out.DefaultBranchDrift = 'RemoteTimeout'; return $out }
    if (-not $ls.Ok) { $out.DefaultBranchDrift = 'RemoteUnreachable'; return $out }

    $remoteTarget = $null
    foreach ($line in $ls.Lines) {
        if ([string]$line -match '^ref:\s+(\S+)\s+HEAD\s*$') { $remoteTarget = $Matches[1]; break }
    }
    if ($null -eq $remoteTarget) { $out.DefaultBranchDrift = 'NoRemoteHead' }
    elseif ($out.RemoteHeadTarget -ne $remoteTarget) {
        $out.DefaultBranchDrift = "Drifted(local=$($out.RemoteHeadTarget);remote=$remoteTarget)"
    } else { $out.DefaultBranchDrift = 'InSync' }
    return $out
}

# ---- D20 标签卫生 ---------------------------------------------------------
# 复用 D3+D4 同一次 for-each-ref 的输出（0 子进程）；缺失时回退到单次调用。
function Get-Dimension-Tags {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ TagCount = 0; AnnotatedTagCount = 0; LightweightTagCount = 0 }

    $facts = $null
    try {
        if ($Repo.PSObject.Properties['TagFacts']) { $facts = $Repo.TagFacts }
    } catch { }
    if ($null -ne $facts) {
        $out.TagCount = [int]$facts.Count
        $out.AnnotatedTagCount = [int]$facts.Annotated
        $out.LightweightTagCount = [int]$facts.Lightweight
        return $out
    }

    $r = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('for-each-ref', '--format=%(objecttype)', 'refs/tags') -TimeoutSec $Config.TimeoutSec
    if (-not $r.Ok) { return $out }
    foreach ($line in $r.Lines) {
        $out.TagCount++
        if ([string]$line -eq 'tag') { $out.AnnotatedTagCount++ } else { $out.LightweightTagCount++ }
    }
    return $out
}

# ---- D23 仓库配置密钥扫描 -------------------------------------------------
# 扫描 .git/config 中的内联凭据与 insteadOf 改写
# ---- D23 仓库配置密钥扫描 -------------------------------------------------
# 扫描 .git/config 中的内联凭据与 insteadOf 改写；命中的值一律脱敏（P0-5）。
# ---- D23 仓库配置密钥扫描 -------------------------------------------------
# 扫描 .git/config 中的内联凭据、URL 内联密码与 insteadOf 改写；
# 命中的值一律脱敏（P0-5）。
function Get-Dimension-ConfigSecrets {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ ConfigSecretFindings = $null }
    $gitDir = Resolve-GitDir -Repo $Repo
    $cfgPath = Join-Path $gitDir 'config'

    $findings = @()
    if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
        $content = Get-TextFileContent -Path $cfgPath -MaxBytes 1MB
        if ($content) {
            foreach ($line in ($content -split "`r?`n")) {
                foreach ($rule in $Script:SecretRules) {
                    $hit = Test-SecretRule -Text $line -Rule $rule
                    if ($hit) {
                        $findings += "$($hit.RuleId)=$(Protect-SecretValue -Value ([string]$hit.Value))"
                        break
                    }
                }
                # URL 内联凭据（https://user:pass@host/...）
                if ($line -match '^\s*url\s*=\s*\S*://[^/\s]+@') {
                    $findings += "url内联凭据: $(Protect-UrlCredential -Url $line.Trim())"
                }
                if ($line -match 'url\..+\.insteadOf') {
                    $findings += "insteadOf改写: $(Protect-UrlCredential -Url $line.Trim())"
                }
                if ($findings.Count -ge 20) { break }
            }
        }
    }
    if ($findings.Count -gt 0) {
        $out.ConfigSecretFindings = Limit-Text ((@($findings | Select-Object -First 10)) -join '; ')
    }
    return $out
}

# ---- D24 index.lock 残留 --------------------------------------------------
function Get-Dimension-IndexLock {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $gitDir = Resolve-GitDir -Repo $Repo
    $has = Test-Path -LiteralPath (Join-Path $gitDir 'index.lock') -PathType Leaf -ErrorAction SilentlyContinue
    return [ordered]@{ IndexLockPresent = [bool]$has }
}

# ---- L1 汇总 -------------------------------------------------------------
function Invoke-RepoDiagnosisL1 {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r = New-RepoResult
    $r['RepoPath'] = $Repo.RepoRoot
    $r['RepoRoot'] = $Repo.RepoRoot
    $r['RepoKind'] = $Repo.RepoKind
    try { $r['GitDir'] = Resolve-GitDir -Repo $Repo } catch { $r['GitDir'] = $null }

    $errors = New-Object System.Collections.Generic.List[string]
    $warns = New-Object System.Collections.Generic.List[string]

    # 并发预取 L1 中互不依赖的 4 条只读命令：把每仓库的串行子进程压成 1 批并发（性能关键项）
    try {
        $logN = [int]$Config.HotspotCommits
        if ($logN -le 0) { $logN = 200 }
        $batchCmds = [ordered]@{
            log     = @('log', '-n', [string]$logN, '--format=%ct', '--name-only')
            status  = @('status', '--porcelain')
            refs    = @('for-each-ref', '--format=%(refname)|%(objecttype)|%(upstream:short)|%(upstream:track)', 'refs/heads', 'refs/tags')
            files   = @('ls-files')
        }
        $Repo | Add-Member -NotePropertyName GitBatch -NotePropertyValue (Invoke-GitBatch -RepoPath $Repo.RepoRoot -Commands $batchCmds -TimeoutSec $Config.TimeoutSec) -Force
    } catch { }

    # 每个维度独立 try/catch：单点失败不影响其余维度（沙箱隔离）。
    # 以函数名字符串派发，便于为单个维度下传裁剪过的超时预算。
    $dims = @(
        @{ Name = 'D1-Activity';        F = 'Get-Dimension-Activity' },
        @{ Name = 'D2-Dirty';           F = 'Get-Dimension-Dirty' },
        @{ Name = 'D3D4-BranchesSync';  F = 'Get-Dimension-BranchesSync' },
        @{ Name = 'D5-Objects';         F = 'Get-Dimension-Objects' },
        @{ Name = 'D7-SecretsWorktree'; F = 'Get-Dimension-SecretsWorktree' },
        @{ Name = 'D8-Hotspot';         F = 'Get-Dimension-Hotspot' },
        @{ Name = 'D9-Hygiene';         F = 'Get-Dimension-Hygiene' },
        @{ Name = 'D10-LfsSubmodule';   F = 'Get-Dimension-LfsSubmodule' },
        @{ Name = 'D11-Topology';       F = 'Get-Dimension-Topology' },
        @{ Name = 'D12-Clone';          F = 'Get-Dimension-CloneCompleteness' },
        @{ Name = 'D13-Reachability';   F = 'Get-Dimension-Reachability' },
        @{ Name = 'D14-Alternates';     F = 'Get-Dimension-ObjectStore' },
        @{ Name = 'D15-ReflogGc';       F = 'Get-Dimension-ReflogGc' },
        @{ Name = 'D16-Hooks';          F = 'Get-Dimension-Hooks' },
        @{ Name = 'D17-Config';         F = 'Get-Dimension-Config' },
        @{ Name = 'D18-Remotes';        F = 'Get-Dimension-Remotes' },
        @{ Name = 'D19-DefaultBranch';  F = 'Get-Dimension-DefaultBranch' },
        @{ Name = 'D20-Tags';           F = 'Get-Dimension-Tags' },
        @{ Name = 'D23-ConfigSecrets';  F = 'Get-Dimension-ConfigSecrets' },
        @{ Name = 'D24-IndexLock';      F = 'Get-Dimension-IndexLock' }
    )
    $r['DimTotal'] = $dims.Count

    $baseTimeout = [int]$Config.TimeoutSec
    $repoBudget = [int]$Config.RepoTimeoutSec
    $budgetExhausted = $false

    foreach ($d in $dims) {
        # 仓库级预算：剩余预算逐维度下传，杜绝 L1 之后无约束（P1）
        $remain = $repoBudget - [int]$sw.Elapsed.TotalSeconds
        if ($remain -le 0) {
            $budgetExhausted = $true
            $r['DimFailCount'] = [int]$r['DimFailCount'] + 1
            $errors.Add("$($d.Name): 仓库级预算 ${repoBudget}s 用尽，未执行")
            continue
        }
        $dimCfg = $Config
        if ($remain -lt $baseTimeout) {
            $dimCfg = @{}
            foreach ($k in $Config.Keys) { $dimCfg[$k] = $Config[$k] }
            $dimCfg['TimeoutSec'] = [Math]::Max(3, $remain)
        }
        try {
            $dim = & $d.F -Repo $Repo -Config $dimCfg
            if ($dim -is [System.Collections.IDictionary]) { Merge-Dimension -Result $r -Dim $dim }
        } catch {
            $r['DimFailCount'] = [int]$r['DimFailCount'] + 1
            $errors.Add("$($d.Name): $($_.Exception.Message)")
            Write-Log "维度 $($d.Name) 失败：$($_.Exception.Message)" 'Warn'
        }
    }
    if ($budgetExhausted) { $warns.Add("仓库预算 ${repoBudget}s 用尽，部分维度未执行") }

    # 汇总告警（Runspace 内 Write-Warning 不会回传宿主流，一律写进结果对象）
    if ($r['Detached'] -eq $true) { $warns.Add('游离 HEAD') }
    if ($r['IndexLockPresent'] -eq $true) { $warns.Add('存在 index.lock 残留') }
    if ($r['IsShallow'] -eq $true) { $warns.Add('浅克隆') }
    if ($r['HasAlternates'] -eq $true) { $warns.Add('对象库 alternates') }
    if ($r['RemoteUrlIssues'] -and ([string]$r['RemoteUrlIssues']) -match '内联凭据') { $warns.Add('远程 URL 含内联凭据') }
    if ($r['FsckStatus'] -eq 'Timeout') { $warns.Add('fsck 超时，完整性结论不可靠') }
    if ($r['FsckStatus'] -eq 'Failed') { $warns.Add('fsck 执行失败') }
    if ([int]$r['SecretFindingCount'] -gt 0) { $warns.Add("工作区发现 $($r['SecretFindingCount']) 处疑似密钥") }
    if ($r['ConfigSecretFindings']) { $warns.Add('仓库配置含凭据/改写') }

    if ($errors.Count -gt 0) { $r['Errors'] = Limit-Text ($errors -join '; ') }
    if ($warns.Count -gt 0) { $r['Warnings'] = Limit-Text ($warns -join '; ') }
    return $r
}

# ============================================================================
# 4. 阶段 B：单仓库诊断 —— L2 重量维度（按需 / 高风险触发）
# ============================================================================

# ---- D3 补充：merge-base 拓扑判定（L2）----------------------------------
# 对每个非当前分支，用 git merge-base --is-ancestor 判定是否已并入主干，
# 未并入者为真正的冗余/悬置分支（比单纯的 ": gone]" 更严谨）。
# ---- D3 补充：已合并未删除的冗余分支（L2）---------------------------------
# P0-8：任务书要的是“已合并进主干但未删除的分支”。原实现把 merge-base 非 0
# （即未合并）的分支记进 DanglingBranches，方向正好相反。现改为独立字段
# MergedButNotDeleted，且不再复用 DanglingBranches 这个 key（P0-6 的 null 覆盖也随之消失）。
function Get-Dimension-BranchTopology {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ MergedBranchCount = $null; MergedButNotDeleted = $null }

    $base = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('symbolic-ref', '--short', 'HEAD') -TimeoutSec $Config.TimeoutSec
    if (-not $base.Ok -or $base.Lines.Count -lt 1) { return $out }   # 游离 HEAD：无“主干”概念
    $baseBranch = ([string]$base.Lines[0]).Trim()
    if ([string]::IsNullOrEmpty($baseBranch)) { return $out }

    $merged = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('branch', '--merged', "refs/heads/$baseBranch", '--format=%(refname:short)') -TimeoutSec $Config.TimeoutSec
    if (-not $merged.Ok) { return $out }

    $redundant = @()
    foreach ($b in $merged.Lines) {
        $name = ([string]$b).Trim()
        if ([string]::IsNullOrEmpty($name)) { continue }
        if ($name -eq $baseBranch) { continue }
        $redundant += $name
    }
    $out.MergedBranchCount = $redundant.Count
    if ($redundant.Count -gt 0) { $out.MergedButNotDeleted = Limit-Text ($redundant -join '; ') }
    return $out
}

# ---- D4 补充：全分支同步状态（L2）---------------------------------------
# ---- D5 补充：git fsck 连通性检查（L2）------------------------------------
# 大仓库 fsck 必然超过 20s，因此使用独立 -FsckTimeoutSec（默认 120），
# 且 Timeout 必须显式进入告警与评分，不能静默漏报损坏仓库（P1）。
function Get-Dimension-Fsck {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ FsckStatus = 'Ok'; FsckIssues = $null }
    $to = [int]$Config.FsckTimeoutSec
    if ($to -le 0) { $to = 120 }
    $r = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('fsck', '--connectivity-only', '--no-dangling') -TimeoutSec $to
    if ($r.TimedOut) {
        $out.FsckStatus = 'Timeout'
        $out.FsckIssues = "fsck 超过 ${to}s 未完成，完整性未验证"
        return $out
    }
    if (-not $r.Ok) {
        $out.FsckStatus = 'Failed'
        $out.FsckIssues = Limit-Text ([string]$r.StdErr)
        return $out
    }
    $issues = @($r.Lines | Where-Object { $_ -match '(?i)(error|warning|broken|missing|corrupt|bad)' })
    if ($issues.Count -gt 0) {
        $out.FsckStatus = 'Issues'
        $out.FsckIssues = Limit-Text ((@($issues | Select-Object -First 10)) -join '; ')
    }
    return $out
}

# ---- D6 历史大文件（Blob）（L2）-----------------------------------------
# 依据：git cat-file --batch-all-objects --batch-check='%(objectname) %(objecttype) %(objectsize)'
# 辅以 git rev-list --objects --all 关联文件路径
# ---- D6 历史大文件（Blob）（L2）-----------------------------------------
# 性能 7：cat-file / rev-list 的输出动辄百万行，改为流式逐行解析，
# 永不把全量输出 -split 成数组；路径映射只为命中阈值的 SHA 建立。
function Get-Dimension-LargeBlobs {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ LargeBlobCount = 0; MaxBlobBytes = 0; TopLargeBlobs = $null }
    $threshold = [long]$Config.LargeBlobMB * 1MB

    $agg = @{
        Count = 0
        Max   = [long]0
        Top   = New-Object System.Collections.Generic.List[object]
    }
    $cb = {
        param($line)
        $p = $line -split '\s+', 3
        if ($p.Count -lt 3) { return $true }
        if ([string]$p[1] -ne 'blob') { return $true }
        $size = [long]0
        if (-not [long]::TryParse([string]$p[2], [ref]$size)) { return $true }
        if ($size -gt $agg.Max) { $agg.Max = $size }
        if ($size -ge $threshold) {
            $agg.Count = [int]$agg.Count + 1
            $agg.Top.Add([pscustomobject]@{ Sha = [string]$p[0]; Size = $size })
            if ($agg.Top.Count -gt 400) {
                $keep = @($agg.Top | Sort-Object Size -Descending | Select-Object -First 100)
                $agg.Top.Clear()
                foreach ($x in $keep) { $agg.Top.Add($x) }
            }
        }
        return $true
    }.GetNewClosure()

    $args1 = @('cat-file', '--batch-all-objects', '--batch-check=%(objectname) %(objecttype) %(objectsize)')
    $st = Invoke-GitStream -RepoPath $Repo.RepoRoot -Arguments $args1 -TimeoutSec $Config.TimeoutSec -OnLine $cb
    if ($st.TimedOut) { return $out }

    $out.MaxBlobBytes = [long]$agg.Max
    $out.LargeBlobCount = [int]$agg.Count
    if ($agg.Count -eq 0) { return $out }

    # 关联文件路径：只为内存中保留的 Top 候选建映射
    $want = @{}
    foreach ($b in $agg.Top) { $want[[string]$b.Sha] = $true }
    $paths = @{}
    if ($want.Count -gt 0) {
        $cb2 = {
            param($line)
            $p = $line -split '\s+', 2
            if ($p.Count -eq 2 -and $want.ContainsKey([string]$p[0])) { $paths[[string]$p[0]] = [string]$p[1] }
            return $true
        }.GetNewClosure()
        $null = Invoke-GitStream -RepoPath $Repo.RepoRoot -Arguments @('rev-list', '--objects', '--all') -TimeoutSec $Config.TimeoutSec -MaxLines 2000000 -OnLine $cb2
    }

    $topTexts = @()
    $sorted = @($agg.Top | Sort-Object Size -Descending | Select-Object -First 10)
    foreach ($b in $sorted) {
        $sha = [string]$b.Sha
        if ($paths.ContainsKey($sha)) { $topTexts += "$sha($($b.Size)) $($paths[$sha])" }
        else { $topTexts += "$sha($($b.Size))" }
    }
    $out.TopLargeBlobs = Limit-Text ($topTexts -join '; ')
    return $out
}

# ---- D7 敏感信息泄露（L2：历史 diff）------------------------------------
# 流式解析 `log -p`，命中即脱敏；count/findings 只在有命中时返回，
# 让 Merge-Dimension 的“跳过 $null”保留 L1 工作区扫描结果（P0-6）。
# 性能：先用联合关键词正则做每行预筛（1 次正则），命中行才进规则循环。
function Get-Dimension-SecretsHistory {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ SecretFindingCount = $null; SecretFindings = $null }
    $n = [int]$Config.SecretScanHistory
    $union = Get-SecretUnionRegex

    $agg = @{ Findings = New-Object System.Collections.Generic.List[object]; Lines = 0 }
    $cb = {
        param($line)
        if ($line -notmatch '^\+' -or $line -match '^\+\+\+') { return $true }
        $agg.Lines = [int]$agg.Lines + 1
        $content = $line.Substring(1)
        if ($content.Length -gt 8000) { $content = $content.Substring(0, 8000) }
        if (-not $union.IsMatch($content)) {
            if ([int]$agg.Lines -ge 500000) { return $false }
            return $true
        }
        foreach ($rule in $Script:SecretRules) {
            $hit = Test-SecretRule -Text $content -Rule $rule
            if ($hit) {
                $agg.Findings.Add([pscustomobject]@{ Rule = $hit.RuleId; Value = $hit.Value })
                break
            }
        }
        if ($agg.Findings.Count -ge 200) { return $false }
        if ([int]$agg.Lines -ge 500000) { return $false }
        return $true
    }.GetNewClosure()

    $null = Invoke-GitStream -RepoPath $Repo.RepoRoot -Arguments @('log', '--all', '-p', '-n', [string]$n, '--format=%H') -TimeoutSec $Config.TimeoutSec -MaxLines 2000000 -OnLine $cb

    $count = $agg.Findings.Count
    if ($count -gt 0) {
        $out.SecretFindingCount = $count
        $texts = @()
        foreach ($fd in ($agg.Findings | Select-Object -First 20)) {
            $texts += "$($fd.Rule)=$(Protect-SecretValue -Value ([string]$fd.Value))@history"
        }
        $out.SecretFindings = Limit-Text ($texts -join '; ')
    }
    return $out
}

# ---- D21 LFS 指针 / smudge 完整性（L2）-----------------------------------
function Get-Dimension-LfsPointer {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $out = [ordered]@{ LFSStatus = $null; LFSMissing = $null; LFSPointerIssues = $null }
    $lv = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('lfs', 'version') -TimeoutSec $Config.TimeoutSec
    if (-not $lv.Ok) { $out.LFSStatus = 'GitLfsNotInstalled'; return $out }
    $st = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('lfs', 'status', '--porcelain') -TimeoutSec $Config.TimeoutSec
    if (-not $st.Ok) { $out.LFSStatus = 'LfsStatusFailed'; return $out }
    $issues = @($st.Lines | Where-Object { $_ -match '^[MDU?]' })
    if ($issues.Count -gt 0) {
        $out.LFSStatus = 'Issues'
        $out.LFSPointerIssues = ($issues | Select-Object -First 10) -join '; '
    } else { $out.LFSStatus = 'Ok' }
    return $out
}

# ---- L2 汇总 -------------------------------------------------------------
function Invoke-RepoDiagnosisL2 {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Result,
        [Parameter(Mandatory)][pscustomobject]$Repo,
        [Parameter(Mandatory)][hashtable]$Config,
        [int]$BudgetSec = 0
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $errors = New-Object System.Collections.Generic.List[string]

    # L2-SyncAllBranches 已并入 L1 的 D3+D4（性能 2），这里不再重复跑全分支 rev-list
    $l2dims = @(
        @{ Name = 'L2-BranchTopology'; F = 'Get-Dimension-BranchTopology' },
        @{ Name = 'L2-Fsck';           F = 'Get-Dimension-Fsck' },
        @{ Name = 'L2-LargeBlobs';     F = 'Get-Dimension-LargeBlobs' },
        @{ Name = 'L2-SecretsHistory'; F = 'Get-Dimension-SecretsHistory' },
        @{ Name = 'L2-LfsPointer';     F = 'Get-Dimension-LfsPointer' }
    )
    $baseTimeout = [int]$Config.TimeoutSec

    foreach ($d in $l2dims) {
        $dimCfg = $Config
        if ($BudgetSec -gt 0) {
            $remain = $BudgetSec - [int]$sw.Elapsed.TotalSeconds
            if ($remain -le 0) {
                $errors.Add("$($d.Name): 仓库预算用尽，未执行")
                break
            }
            if ($remain -lt $baseTimeout) {
                $dimCfg = @{}
                foreach ($k in $Config.Keys) { $dimCfg[$k] = $Config[$k] }
                $dimCfg['TimeoutSec'] = [Math]::Max(3, $remain)
            }
        }
        try {
            $dim = & $d.F -Repo $Repo -Config $dimCfg
            if ($dim -isnot [System.Collections.IDictionary]) { continue }

            if ($d.Name -eq 'L2-SecretsHistory') {
                # 历史命中与工作区命中是两类证据，计数累加、明细追加（绝不覆盖 L1）
                $add = 0
                if ($null -ne $dim['SecretFindingCount']) { $add = [int]$dim['SecretFindingCount'] }
                if ($add -gt 0) {
                    $Result['SecretFindingCount'] = [int]$Result['SecretFindingCount'] + $add
                    $cur = ''
                    if ($null -ne $Result['SecretFindings']) { $cur = [string]$Result['SecretFindings'] }
                    $new = [string]$dim['SecretFindings']
                    if ([string]::IsNullOrEmpty($cur)) { $Result['SecretFindings'] = $new }
                    else { $Result['SecretFindings'] = Limit-Text ("$cur; $new") }
                }
                continue
            }

            Merge-Dimension -Result $Result -Dim $dim
        } catch {
            $errors.Add("$($d.Name): $($_.Exception.Message)")
            Write-Log "L2 维度 $($d.Name) 失败：$($_.Exception.Message)" 'Warn'
        }
    }

    if ($errors.Count -gt 0) {
        $existing = ''
        if ($null -ne $Result['Errors']) { $existing = [string]$Result['Errors'] }
        $joined = $errors -join '; '
        if ([string]::IsNullOrEmpty($existing)) { $Result['Errors'] = Limit-Text $joined }
        else { $Result['Errors'] = Limit-Text ("$existing | $joined") }
    }
    return $Result
}

# ============================================================================
# 5. 风险评分模型
# ============================================================================

function Compute-RiskScore {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$R,
        [Parameter(Mandatory)][hashtable]$Config
    )
    $score = 0

    # 活跃度
    if ($R['ActivityStatus'] -eq 'Zombie') { $score += 25 }
    elseif ($R['ActivityStatus'] -eq 'Stale') { $score += 8 }

    # 游离 HEAD
    if ($R['Detached'] -eq $true) { $score += 8 }

    # 悬置分支（上游已 gone）
    $dangling = [int]$R['DanglingBranchCount']
    if ($dangling -ge 5) { $score += [Math]::Min(15, 10 + ($dangling - 5)) }
    elseif ($dangling -gt 0) { $score += [Math]::Min(5, $dangling) }

    # 无上游分支
    $noUp = 0
    $noUpText = [string]$R['BranchesNoUpstream']
    if (-not [string]::IsNullOrEmpty($noUpText)) {
        $noUp = @($noUpText -split ';' | Where-Object { $_ -ne '' }).Count
    }
    if ($noUp -ge 3) { $score += 10 }

    # 同步状态（D4 已按全分支汇总）
    if ([int]$R['BranchesBehind'] -ge 50) { $score += 10 }
    if ($R['SyncStatus'] -eq 'Diverged') { $score += 6 }

    # 脏状态与 stash
    if ($R['DirtyStatus'] -eq 'Dirty' -and [int]$R['StashCount'] -ge 10) { $score += 8 }

    # fsck（Timeout 视为完整性未验证，计入风险，不允许静默漏报）
    if ($R['FsckStatus'] -eq 'Issues' -or $R['FsckStatus'] -eq 'Failed' -or $R['FsckStatus'] -eq 'Timeout') { $score += 15 }

    # 大文件
    if ([int]$R['LargeBlobCount'] -ge 5 -or [long]$R['MaxBlobBytes'] -ge 100MB) { $score += 12 }

    # 敏感信息
    $secretCount = [int]$R['SecretFindingCount']
    if ($secretCount -ge 1) { $score += [Math]::Min(30, 20 + 5 * [Math]::Max(0, $secretCount - 1)) }
    $cfgSecret = 0
    if ($R['ConfigSecretFindings']) {
        $cfgSecret = @(([string]$R['ConfigSecretFindings']) -split ';' | Where-Object { $_ -ne '' }).Count
    }
    if ($cfgSecret -ge 1) { $score += 15 }

    # 项目卫生
    if ($R['HasLicense'] -eq $false) { $score += 5 }

    # LFS / 子模块
    if ($R['LFSPointerIssues']) { $score += 10 }
    if ($R['LFSMissing']) { $score += 5 }
    if ([int]$R['SubmoduleUninitialized'] -gt 0 -or [int]$R['SubmoduleDrifted'] -gt 0) { $score += 8 }

    # 浅克隆 / 部分克隆
    if ($R['IsShallow'] -eq $true) { $score += 6 }
    if ($R['IsPromisor'] -eq $true) { $score += 6 }

    # replace-refs / grafts
    if ([int]$R['ReplaceRefCount'] -gt 0 -or $R['HasGrafts'] -eq $true) { $score += 6 }

    # alternates
    if ($R['HasAlternates'] -eq $true) { $score += 4 }

    # reflog 膨胀
    if ([int]$R['ReflogCount'] -ge 1000) { $score += 5 }

    # Hooks 异常
    if ([int]$R['HookCount'] -ge 3) { $score += 5 }

    # 配置冲突
    if ($R['ConfigConflicts']) { $score += 5 }

    # 远程 URL 内联凭据（HTTPS 本身不再算缺陷，P2）
    if ([string]$R['RemoteUrlIssues'] -match '内联凭据') { $score += 15 }

    # 默认分支漂移（仅在 -CheckRemoteHead 下才会算出 Drifted）
    $drift = [string]$R['DefaultBranchDrift']
    if ($drift -match '^(Drifted|RemoteUnreachable|RemoteTimeout)') { $score += 5 }

    # index.lock 残留
    if ($R['IndexLockPresent'] -eq $true) { $score += 10 }

    $score = [Math]::Min(100, [Math]::Max(0, $score))
    $level = 'Low'
    if ($score -ge 70) { $level = 'High' }
    elseif ($score -ge 40) { $level = 'Medium' }
    return [ordered]@{ RiskScore = $score; RiskLevel = $level }
}

# ============================================================================
# 6. 单仓库诊断编排：L1 -> 初评 -> 判定是否补跑 L2 -> 复评
# ============================================================================

# 追加告警，绝不覆盖已有内容（P0-6：原实现直接赋值，丢掉了 L1 的游离 HEAD / index.lock 告警）
function Add-RepoWarning {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Result, [string]$Message)
    if ([string]::IsNullOrEmpty($Message)) { return }
    $cur = ''
    if ($null -ne $Result['Warnings']) { $cur = [string]$Result['Warnings'] }
    if ([string]::IsNullOrEmpty($cur)) { $Result['Warnings'] = Limit-Text $Message }
    elseif ($cur -notlike "*$Message*") { $Result['Warnings'] = Limit-Text ("$cur; $Message") }
}

function Invoke-RepoDiagnosis {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [Parameter(Mandatory)][hashtable]$Config)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r = New-RepoResult
    $r['RepoPath'] = $Repo.RepoRoot
    $r['RepoRoot'] = $Repo.RepoRoot
    $r['RepoKind'] = $Repo.RepoKind

    # 可用性预检（性能 1）：Normal 仓库且 .git/HEAD 与 objects 都在时，直接信任发现阶段
    # 解析出的 git 目录，省掉每仓库一次 rev-parse 子进程；可疑形态才真正去探测。
    $gd = $null
    $seeded = $null
    try { if ($Repo.PSObject.Properties['GitDirResolved']) { $seeded = [string]$Repo.GitDirResolved } } catch { }
    $trusted = $false
    if ($Repo.RepoKind -eq 'Normal' -and -not [string]::IsNullOrEmpty($seeded)) {
        $trusted = (Test-Path -LiteralPath (Join-Path $seeded 'HEAD') -PathType Leaf) -and
                   (Test-Path -LiteralPath (Join-Path $seeded 'objects') -PathType Container)
    }
    if ($trusted) {
        $gd = $seeded
    } else {
        $probe = Invoke-GitOut -RepoPath $Repo.RepoRoot -GitArgs @('rev-parse', '--git-dir') -TimeoutSec $Config.TimeoutSec
        if (-not $probe.Ok -or $probe.Lines.Count -lt 1) {
            $reason = 'git rev-parse --git-dir 失败'
            if ($probe.TimedOut) { $reason = 'git rev-parse --git-dir 超时' }
            elseif (-not [string]::IsNullOrEmpty([string]$probe.StdErr)) { $reason = 'git rev-parse --git-dir 失败: ' + (([string]$probe.StdErr).Trim()) }
            $r['Skipped'] = $true
            $r['SkipReason'] = Limit-Text $reason
            $sw.Stop(); $r['ElapsedMs'] = $sw.ElapsedMilliseconds
            return $r
        }
        $gd = ([string]$probe.Lines[0]).Trim()
        if (-not [System.IO.Path]::IsPathRooted($gd)) {
            $gd = [System.IO.Path]::GetFullPath((Join-Path $Repo.RepoRoot $gd))
        }
    }
    Set-RepoGitDir -Repo $Repo -GitDir $gd
    $r['GitDir'] = $gd

    # ---- L1 ----
    try {
        $r = Invoke-RepoDiagnosisL1 -Repo $Repo -Config $Config
    } catch {
        $r['Skipped'] = $true
        $r['SkipReason'] = Limit-Text "L1 诊断异常: $($_.Exception.Message)"
        $sw.Stop(); $r['ElapsedMs'] = $sw.ElapsedMilliseconds
        return $r
    }
    $r['DimensionsRun'] = 'L1'

    # ---- 初步风险评分，决定是否补跑 L2 ----
    $risk = Compute-RiskScore -R $r -Config $Config
    $r['RiskScore'] = $risk['RiskScore']
    $r['RiskLevel'] = $risk['RiskLevel']

    $runL2 = [bool]$Config.L2 -or ([bool]$Config.L2OnHighRisk -and $r['RiskLevel'] -eq 'High')
    if ($runL2) {
        $remain = [int]([double]$Config.RepoTimeoutSec - $sw.Elapsed.TotalSeconds)
        if ($remain -gt 0) {
            try {
                $r = Invoke-RepoDiagnosisL2 -Result $r -Repo $Repo -Config $Config -BudgetSec $remain
                $r['DimensionsRun'] = 'L1+L2'
            } catch {
                Add-RepoWarning -Result $r -Message "L2 诊断失败: $($_.Exception.Message)"
            }
            $risk = Compute-RiskScore -R $r -Config $Config
            $r['RiskScore'] = $risk['RiskScore']
            $r['RiskLevel'] = $risk['RiskLevel']
        } else {
            Add-RepoWarning -Result $r -Message "仓库诊断超过 $($Config.RepoTimeoutSec)s，跳过 L2"
        }
    }

    $sw.Stop()
    $r['ElapsedMs'] = $sw.ElapsedMilliseconds
    return $r
}

# ============================================================================
# 7. 报告导出
# ============================================================================

# ---------------------------------------------------------------------------
# 报告模型：JSON（面向 Agent 的主产物）与 HTML（人类阅读）共用同一份数据结构，
# 由 Get-ReportModel 一次生成，杜绝“两套统计逻辑”导致的计数漂移。
# ---------------------------------------------------------------------------
$Script:SchemaVersion = '1.0'

# 字段 → JSON 原生类型。未列出的字段按原值输出（字符串或 null）。
$Script:FieldTypes = @{
    RiskScore = 'int'; FromCache = 'bool'; ElapsedMs = 'long'
    DimFailCount = 'int'; DimTotal = 'int'
    LastCommitUnix = 'long'; DaysSinceLastCommit = 'int'
    DirtyFileCount = 'int'; UntrackedCount = 'int'; StashCount = 'int'
    BranchCount = 'int'; DanglingBranchCount = 'int'; MergedBranchCount = 'int'
    BranchesAhead = 'int'; BranchesBehind = 'int'
    LooseObjects = 'int'; InPack = 'int'; PackCount = 'int'; SizePackMB = 'double'
    PrunePackable = 'int'; GarbageMB = 'double'
    LargeBlobCount = 'int'; MaxBlobBytes = 'long'
    SecretFindingCount = 'int'; HotspotScore = 'int'; HygieneScore = 'int'
    LFSTrackedCount = 'int'; SubmoduleCount = 'int'; WorktreeCount = 'int'
    ReplaceRefCount = 'int'; ReflogCount = 'int'; HookCount = 'int'
    ConfigLayerCount = 'int'; RemoteCount = 'int'
    TagCount = 'int'; AnnotatedTagCount = 'int'; LightweightTagCount = 'int'
    SubmoduleUninitialized = 'int'; SubmoduleDrifted = 'int'
    Detached = 'bool'; HasReadme = 'bool'; HasLicense = 'bool'; HasGitignore = 'bool'
    IsShallow = 'bool'; IsPromisor = 'bool'; HasGrafts = 'bool'; HasCommitGraph = 'bool'
    HasAlternates = 'bool'; IndexLockPresent = 'bool'; Skipped = 'bool'
}

# 以分号拼串保存的列表字段：JSON 里一律还原成真数组。
$Script:ArrayFields = @(
    'DanglingBranches','BranchesNoUpstream','MergedButNotDeleted','TopLargeBlobs',
    'SecretFindings','HotspotTopFiles','Worktrees','HookIssues','ConfigConflicts',
    'RemoteUrls','RemoteUrlIssues','ConfigSecretFindings','FsckIssues','LFSMissing',
    'SubmoduleIssues','LFSPointerIssues','SyncDetail','Errors','Warnings'
)

# 维度定义：ID / 名称 / 产出字段 / 所属执行阶段（L1 / L2 / L1+L2）。
# JSON 的 dimensions、summary.dimensionCoverage 与 HTML 的维度汇总表全部来自这张表。
$Script:DimensionTable = @(
    @{ Id = 'D1';  Name = '活跃度（僵尸/陈旧）';     Phase = 'L1';    Fields = @('LastCommitUnix','LastCommitDate','DaysSinceLastCommit','ActivityStatus') },
    @{ Id = 'D2';  Name = '工作区脏状态/Stash';      Phase = 'L1';    Fields = @('DirtyStatus','DirtyFileCount','UntrackedCount','StashCount') },
    @{ Id = 'D3';  Name = '悬置/已合并未删分支';      Phase = 'L1';    Fields = @('BranchCount','DanglingBranchCount','DanglingBranches','BranchesNoUpstream','MergedBranchCount','MergedButNotDeleted') },
    @{ Id = 'D4';  Name = '本地/远程同步';           Phase = 'L1';    Fields = @('SyncStatus','BranchesAhead','BranchesBehind','SyncDetail') },
    @{ Id = 'D5';  Name = '对象库完整性/体积';       Phase = 'L1+L2'; Fields = @('LooseObjects','InPack','PackCount','SizePackMB','PrunePackable','GarbageMB','FsckStatus','FsckIssues') },
    @{ Id = 'D6';  Name = '历史大文件';              Phase = 'L2';    Fields = @('LargeBlobCount','MaxBlobBytes','TopLargeBlobs') },
    @{ Id = 'D7';  Name = '敏感信息泄露（工作区）';   Phase = 'L1';    Fields = @('SecretFindingCount','SecretFindings') },
    @{ Id = 'D8';  Name = '代码热点';                Phase = 'L1';    Fields = @('HotspotTopFiles','HotspotScore') },
    @{ Id = 'D9';  Name = '项目卫生';                Phase = 'L1';    Fields = @('HasReadme','HasLicense','HasGitignore','HygieneScore') },
    @{ Id = 'D10'; Name = 'LFS/子模块';              Phase = 'L1';    Fields = @('LFSTrackedCount','LFSStatus','LFSMissing','SubmoduleCount','SubmoduleIssues') },
    @{ Id = 'D11'; Name = '游离 HEAD/工作树';        Phase = 'L1';    Fields = @('Detached','WorktreeCount','Worktrees') },
    @{ Id = 'D12'; Name = '浅克隆/部分克隆';         Phase = 'L1';    Fields = @('IsShallow','IsPromisor','PartialCloneFilter','CloneCompleteness') },
    @{ Id = 'D13'; Name = 'replace-refs/grafts';     Phase = 'L1';    Fields = @('ReplaceRefCount','HasGrafts','HasCommitGraph') },
    @{ Id = 'D14'; Name = '对象库 alternates';       Phase = 'L1';    Fields = @('HasAlternates','AlternatesTarget') },
    @{ Id = 'D15'; Name = 'reflog/gc 状态';          Phase = 'L1';    Fields = @('ReflogCount','GcAuto','GcAutoDelta','ReflogBloat') },
    @{ Id = 'D16'; Name = 'Hooks 异常';              Phase = 'L1';    Fields = @('HookCount','HooksPath','HookIssues') },
    @{ Id = 'D17'; Name = '配置分层冲突';            Phase = 'L1';    Fields = @('ConfigLayerCount','ConfigConflicts') },
    @{ Id = 'D18'; Name = '远程 URL 卫生';           Phase = 'L1';    Fields = @('RemoteCount','RemoteUrls','RemoteUrlIssues') },
    @{ Id = 'D19'; Name = '默认分支漂移';            Phase = 'L1';    Fields = @('DefaultBranchDrift','RemoteHeadTarget') },
    @{ Id = 'D20'; Name = '标签卫生';                Phase = 'L1';    Fields = @('TagCount','AnnotatedTagCount','LightweightTagCount') },
    @{ Id = 'D21'; Name = 'LFS 指针完整性';          Phase = 'L2';    Fields = @('LFSPointerIssues') },
    @{ Id = 'D22'; Name = '子模块游离/未初始化';      Phase = 'L1';    Fields = @('SubmoduleUninitialized','SubmoduleDrifted') },
    @{ Id = 'D23'; Name = '仓库配置密钥';            Phase = 'L1';    Fields = @('ConfigSecretFindings') },
    @{ Id = 'D24'; Name = 'index.lock 残留';         Phase = 'L1';    Fields = @('IndexLockPresent') }
)

# 维度语义图例：每个维度"什么情况判为异常"（供 dimensionLegend 输出，HTML 图例同源）。
# 这张表是维度语义的单一来源：agent 读 results.json 的 dimensionLegend 即可，
# 不必回去读脚本源码；HTML 的维度表也从这里取 badWhen 文案。
$Script:DimensionBadWhen = @{
    'D1'  = '超过 StaleDays 天无提交 → Stale；超过 ZombieDays 天 → Zombie'
    'D2'  = '工作区有未提交改动（Dirty）或有 stash 堆积'
    'D3'  = '存在上游已删除（gone）的分支，或已合并进默认分支却未删除的分支'
    'D4'  = '本地与上游分叉（Diverged）、落后过多，或分支无上游'
    'D5'  = 'fsck 报损坏/异常，或对象库体积/垃圾对象过多'
    'D6'  = '历史中存在超过 LargeBlobMB 的大文件（仅 L2）'
    'D7'  = '工作区文件中命中敏感信息规则（仅输出脱敏指纹）'
    'D8'  = '单个文件变更次数异常集中，提示耦合或生成物入库'
    'D9'  = '缺少 README / LICENSE / .gitignore 等基础卫生文件'
    'D10' = 'LFS 对象缺失，或子模块存在未初始化/游离'
    'D11' = 'HEAD 处于游离状态，或存在失效关联工作树'
    'D12' = '浅克隆或缺对象的部分克隆（promisor），历史不完整'
    'D13' = '存在 replace-refs 或 grafts，历史被改写'
    'D14' = '对象库通过 alternates 引用外部路径，仓库不自包含'
    'D15' = 'reflog 膨胀或 gc 配置会阻止自动回收'
    'D16' = '存在自定义 hooks 或 hooksPath 指向异常'
    'D17' = '多层 git config 之间同键冲突'
    'D18' = '远程 URL 内联凭据，或远程配置异常'
    'D19' = '远程默认分支与本地默认分支漂移（需 -CheckRemoteHead）'
    'D20' = '标签数量异常或存在轻量标签混用'
    'D21' = 'LFS 指针文件内容损坏或对象未上传（仅 L2）'
    'D22' = '子模块未初始化或指向的 commit 漂移'
    'D23' = '.git/config 中存放凭据或改写配置'
    'D24' = '存在 .git/index.lock 残留，提示上次 git 操作非正常结束'
}

# 单字段类型归一（内联在 ConvertTo-ReportRecord 里，避免每仓库 90+ 次函数调用）。
# 数组字段用哈希表做 O(1) 判定，避免 -contains 的线性扫描。
$Script:ArrayFieldSet = @{}
foreach ($f in $Script:ArrayFields) { $Script:ArrayFieldSet[$f] = $true }
$Script:FieldTypeMap = @{}
foreach ($k in $Script:FieldTypes.Keys) { $Script:FieldTypeMap[$k] = [string]$Script:FieldTypes[$k] }

function New-ReportIssue {
    param([string]$Code, [string]$Severity, [string]$Dimension, [string]$Message)
    return [ordered]@{ code = $Code; severity = $Severity; dimension = $Dimension; message = $Message }
}

# 结构化 issue：把散落在各字段里的“命中”翻译成 Agent 可枚举的清单。
# 这里刻意写成直路 if 分支（而不是 30 次脚本块调用）：200 仓库实测省数秒。
function Get-RepoIssues {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Fields)
    $issues = New-Object System.Collections.Generic.List[object]

    # D1 活跃度
    if ($Fields['ActivityStatus'] -eq 'Zombie') {
        $issues.Add((New-ReportIssue -Code 'ZOMBIE_REPO' -Severity 'high' -Dimension 'D1' -Message "超过 $($Fields['DaysSinceLastCommit']) 天无提交（僵尸仓库）"))
    } elseif ($Fields['ActivityStatus'] -eq 'Stale') {
        $issues.Add((New-ReportIssue -Code 'STALE_REPO' -Severity 'medium' -Dimension 'D1' -Message "超过 $($Fields['DaysSinceLastCommit']) 天无提交（停滞）"))
    }
    # D2 工作区
    if ($Fields['DirtyStatus'] -eq 'Dirty') {
        $issues.Add((New-ReportIssue -Code 'DIRTY_WORKTREE' -Severity 'info' -Dimension 'D2' -Message "工作区有 $($Fields['DirtyFileCount']) 个变更文件（未跟踪 $($Fields['UntrackedCount'])）"))
    }
    if ([int]$Fields['StashCount'] -ge 10) {
        $issues.Add((New-ReportIssue -Code 'STASH_BLOAT' -Severity 'medium' -Dimension 'D2' -Message "stash 堆积 $($Fields['StashCount']) 条"))
    }
    # D3 分支
    if ([int]$Fields['DanglingBranchCount'] -gt 0) {
        $issues.Add((New-ReportIssue -Code 'DANGLING_BRANCHES' -Severity 'medium' -Dimension 'D3' -Message "$($Fields['DanglingBranchCount']) 个分支的上游已消失（gone）"))
    }
    if ([int]$Fields['MergedBranchCount'] -gt 0) {
        $issues.Add((New-ReportIssue -Code 'MERGED_BRANCHES_NOT_DELETED' -Severity 'info' -Dimension 'D3' -Message "$($Fields['MergedBranchCount']) 个已合并分支未删除"))
    }
    if (@($Fields['BranchesNoUpstream']).Count -ge 3) {
        $issues.Add((New-ReportIssue -Code 'MANY_BRANCHES_WITHOUT_UPSTREAM' -Severity 'medium' -Dimension 'D3' -Message "$(@($Fields['BranchesNoUpstream']).Count) 个本地分支没有上游"))
    }
    # D4 同步
    if ($Fields['SyncStatus'] -eq 'Diverged') {
        $issues.Add((New-ReportIssue -Code 'SYNC_DIVERGED' -Severity 'medium' -Dimension 'D4' -Message '本地与上游已分叉'))
    }
    if ([int]$Fields['BranchesBehind'] -ge 50) {
        $issues.Add((New-ReportIssue -Code 'SYNC_BEHIND_FAR' -Severity 'medium' -Dimension 'D4' -Message "落后上游 $($Fields['BranchesBehind']) 个提交"))
    }
    # D5 完整性
    if (@('Issues', 'Failed') -contains [string]$Fields['FsckStatus']) {
        $issues.Add((New-ReportIssue -Code 'FSCK_FAILED' -Severity 'high' -Dimension 'D5' -Message "fsck 报告问题：$($Fields['FsckIssues'])"))
    } elseif ([string]$Fields['FsckStatus'] -eq 'Timeout') {
        $issues.Add((New-ReportIssue -Code 'FSCK_TIMEOUT' -Severity 'medium' -Dimension 'D5' -Message 'fsck 超时，完整性未验证'))
    }
    # D6 大文件
    if ([int]$Fields['LargeBlobCount'] -gt 0) {
        $mb = [Math]::Round([double]$Fields['MaxBlobBytes'] / 1MB, 1)
        $issues.Add((New-ReportIssue -Code 'LARGE_BLOBS' -Severity 'medium' -Dimension 'D6' -Message "历史中有 $($Fields['LargeBlobCount']) 个大文件，最大 $mb MB"))
    }
    # D7 工作区密钥
    if ([int]$Fields['SecretFindingCount'] -gt 0) {
        $issues.Add((New-ReportIssue -Code 'SECRET_IN_WORKTREE' -Severity 'high' -Dimension 'D7' -Message "工作区命中 $($Fields['SecretFindingCount']) 处疑似密钥（值已脱敏）"))
    }
    # D9 卫生
    if ($Fields['HasLicense'] -eq $false) {
        $issues.Add((New-ReportIssue -Code 'MISSING_LICENSE' -Severity 'info' -Dimension 'D9' -Message '根目录缺少 LICENSE'))
    }
    # D10 LFS / 子模块
    if (-not [string]::IsNullOrEmpty([string]$Fields['LFSMissing'])) {
        $issues.Add((New-ReportIssue -Code 'LFS_MISSING' -Severity 'medium' -Dimension 'D10' -Message "LFS 对象缺失：$($Fields['LFSMissing'])"))
    }
    # D11 游离 HEAD
    if ($Fields['Detached'] -eq $true) {
        $issues.Add((New-ReportIssue -Code 'DETACHED_HEAD' -Severity 'medium' -Dimension 'D11' -Message 'HEAD 处于游离状态'))
    }
    # D12 克隆完整性
    if ($Fields['IsShallow'] -eq $true) {
        $issues.Add((New-ReportIssue -Code 'SHALLOW_CLONE' -Severity 'info' -Dimension 'D12' -Message '浅克隆（历史不完整）'))
    }
    if ($Fields['IsPromisor'] -eq $true) {
        $issues.Add((New-ReportIssue -Code 'PARTIAL_CLONE' -Severity 'info' -Dimension 'D12' -Message "部分克隆（filter=$($Fields['PartialCloneFilter'])）"))
    }
    # D13 replace / grafts
    if (([int]$Fields['ReplaceRefCount'] -gt 0) -or ($Fields['HasGrafts'] -eq $true)) {
        $issues.Add((New-ReportIssue -Code 'REPLACE_REFS' -Severity 'medium' -Dimension 'D13' -Message "存在 replace-refs ($($Fields['ReplaceRefCount'])) 或 grafts"))
    }
    # D14 alternates
    if ($Fields['HasAlternates'] -eq $true) {
        $issues.Add((New-ReportIssue -Code 'OBJECT_ALTERNATES' -Severity 'info' -Dimension 'D14' -Message "对象库依赖 alternates：$($Fields['AlternatesTarget'])"))
    }
    # D15 reflog
    if ([int]$Fields['ReflogCount'] -ge 1000) {
        $issues.Add((New-ReportIssue -Code 'REFLOG_BLOAT' -Severity 'info' -Dimension 'D15' -Message "reflog $($Fields['ReflogCount']) 条，建议 gc"))
    }
    # D16 hooks
    if ([int]$Fields['HookCount'] -ge 3) {
        $issues.Add((New-ReportIssue -Code 'HOOKS_ANOMALY' -Severity 'info' -Dimension 'D16' -Message "自定义 hooks $($Fields['HookCount']) 个：$($Fields['HookIssues'])"))
    }
    # D17 配置冲突
    if (@($Fields['ConfigConflicts']).Count -gt 0) {
        $issues.Add((New-ReportIssue -Code 'CONFIG_LAYER_CONFLICT' -Severity 'medium' -Dimension 'D17' -Message "配置分层冲突：$($Fields['ConfigConflicts'])"))
    }
    # D18 远程 URL 凭据
    if ((@($Fields['RemoteUrlIssues']) -join ';') -match '内联凭据') {
        $issues.Add((New-ReportIssue -Code 'REMOTE_CREDENTIALS' -Severity 'high' -Dimension 'D18' -Message '远程 URL 含内联凭据（报告中已脱敏）'))
    }
    # D19 默认分支漂移
    if ([string]$Fields['DefaultBranchDrift'] -match '^(Drifted|RemoteUnreachable|RemoteTimeout)') {
        $issues.Add((New-ReportIssue -Code 'DEFAULT_BRANCH_DRIFT' -Severity 'low' -Dimension 'D19' -Message "默认分支漂移：$($Fields['DefaultBranchDrift'])"))
    }
    # D21 LFS 指针
    if (-not [string]::IsNullOrEmpty([string]$Fields['LFSPointerIssues'])) {
        $issues.Add((New-ReportIssue -Code 'LFS_POINTER_ISSUES' -Severity 'medium' -Dimension 'D21' -Message "LFS 指针异常：$($Fields['LFSPointerIssues'])"))
    }
    # D22 子模块
    if ([int]$Fields['SubmoduleUninitialized'] -gt 0) {
        $issues.Add((New-ReportIssue -Code 'SUBMODULE_NOT_INITIALIZED' -Severity 'medium' -Dimension 'D22' -Message "$($Fields['SubmoduleUninitialized']) 个子模块未初始化"))
    }
    if ([int]$Fields['SubmoduleDrifted'] -gt 0) {
        $issues.Add((New-ReportIssue -Code 'SUBMODULE_DRIFTED' -Severity 'medium' -Dimension 'D22' -Message "$($Fields['SubmoduleDrifted']) 个子模块 HEAD 与记录不一致"))
    }
    # D23 配置密钥
    if (@($Fields['ConfigSecretFindings']).Count -gt 0) {
        $issues.Add((New-ReportIssue -Code 'SECRET_IN_CONFIG' -Severity 'high' -Dimension 'D23' -Message "仓库配置命中 $(@($Fields['ConfigSecretFindings']).Count) 处凭据（值已脱敏）"))
    }
    # D24 index.lock
    if ($Fields['IndexLockPresent'] -eq $true) {
        $issues.Add((New-ReportIssue -Code 'INDEX_LOCK' -Severity 'medium' -Dimension 'D24' -Message '存在 index.lock 残留（可能有中断的 git 操作）'))
    }

    return $issues.ToArray()
}

# 单仓库结果 → 报告记录（原生类型 + 维度视图 + 结构化 issue）
function ConvertTo-ReportRecord {
    param([Parameter(Mandatory)]$Result)
    $fields = [ordered]@{}
    foreach ($k in $Result.Keys) {
        $v = $Result[$k]
        if ($Script:ArrayFieldSet.ContainsKey($k)) {
            # 列表字段必须保持“真数组”：单元素数组不能被 PowerShell 折叠成字符串。
            if ($null -eq $v -or [string]::IsNullOrWhiteSpace([string]$v)) {
                $fields[$k] = @()
            } else {
                $fields[$k] = @(([string]$v) -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
            }
            continue
        }
        if ($null -eq $v) { $fields[$k] = $null; continue }
        $t = [string]$Script:FieldTypeMap[$k]
        if ($t -eq 'int') { $fields[$k] = [int]$v }
        elseif ($t -eq 'long') { $fields[$k] = [long]$v }
        elseif ($t -eq 'double') { $fields[$k] = [double]$v }
        elseif ($t -eq 'bool') {
            if ($v -is [bool]) { $fields[$k] = [bool]$v }
            else {
                $sv = [string]$v
                if ($sv -eq 'True') { $fields[$k] = $true }
                elseif ($sv -eq 'False') { $fields[$k] = $false }
                else { $fields[$k] = [bool]$v }
            }
        }
        else {
            if ($v -is [string]) { $fields[$k] = (Limit-Text -Text $v) } else { $fields[$k] = $v }
        }
    }

    $repoPath = [string]$fields['RepoPath']
    $name = $repoPath
    try { $name = [System.IO.Path]::GetFileName($repoPath.TrimEnd('\', '/')) } catch { }

    $status = 'ok'
    if ($fields['Skipped'] -eq $true) { $status = 'skipped' }
    elseif ([int]$fields['DimFailCount'] -gt 0 -or @($fields['Errors']).Count -gt 0) { $status = 'partial' }

    $issues = @(Get-RepoIssues -Fields $fields)

    $dimsRun = [string]$fields['DimensionsRun']
    $dims = [ordered]@{}
    $dimsRunIds = New-Object System.Collections.Generic.List[string]
    foreach ($d in $Script:DimensionTable) {
        $ran = $true
        if ($d.Phase -eq 'L2') { $ran = ($dimsRun -match 'L2') }
        elseif ($d.Phase -eq 'L1+L2') { $ran = $true }
        if ($ran) { $dimsRunIds.Add([string]$d.Id) }

        $dimFields = [ordered]@{}
        foreach ($f in $d.Fields) {
            if (-not $fields.Contains($f)) { continue }
            # 三态：维度未运行 → 字段为 null，绝不暴露默认占位值。
            # 否则 "0 / false / []" 与"已检查且正常"无法区分（会被误判为健康）。
            if (-not $ran) { $dimFields[$f] = $null }
            else { $dimFields[$f] = $fields[$f] }
            # 顶层 fields 同步：保持扁平字段与维度视图一致，避免两处结论打架
            if (-not $ran) { $fields[$f] = $null }
        }
        $dimIssues = @($issues | Where-Object { [string]$_['dimension'] -eq $d.Id })
        $dims[$d.Id] = [ordered]@{
            id = $d.Id; name = $d.Name; phase = $d.Phase; ran = [bool]$ran
            fields = $dimFields; issues = $dimIssues
        }
    }

    return [ordered]@{
        path           = $repoPath
        name           = $name
        gitDir         = $fields['GitDir']
        repoKind       = $fields['RepoKind']
        riskLevel      = $fields['RiskLevel']
        riskScore      = $fields['RiskScore']
        dimensionsRun  = $dimsRun
        dimensionsRunIds = @($dimsRunIds.ToArray())
        status         = $status
        skipped        = [bool]$fields['Skipped']
        skipReason     = $fields['SkipReason']
        fromCache      = [bool]$fields['FromCache']
        elapsedMs      = $fields['ElapsedMs']
        dimTotal       = $fields['DimTotal']
        dimFailCount   = $fields['DimFailCount']
        issues         = $issues
        warnings       = @($fields['Warnings'])
        errors         = @($fields['Errors'])
        dimensions     = $dims
        fields         = $fields
    }
}

# 汇总 + meta：JSON 与 HTML 都消费这一份模型。
function Get-ReportModel {
    param(
        [Parameter(Mandatory)][object]$Results,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Meta
    )
    $records = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($Results)) { $records.Add((ConvertTo-ReportRecord -Result $r)) }

    $riskCounts = [ordered]@{ High = 0; Medium = 0; Low = 0; Unknown = 0 }
    $skipped = 0
    $failed = 0
    $fromCache = 0
    $l2 = 0
    $scoreSum = 0.0
    $reasonMap = @{}
    foreach ($r in $records) {
        $lv = [string]$r['riskLevel']
        if ([string]::IsNullOrEmpty($lv)) { $lv = 'Unknown' }
        if ($riskCounts.Contains($lv)) { $riskCounts[$lv] = [int]$riskCounts[$lv] + 1 }
        else { $riskCounts['Unknown'] = [int]$riskCounts['Unknown'] + 1 }
        if ($r['status'] -eq 'skipped') {
            $skipped++
            $k = [string]$r['skipReason']
            if ([string]::IsNullOrEmpty($k)) { $k = '(未说明)' }
            $reasonMap[$k] = [int]$reasonMap[$k] + 1
        }
        if ($r['status'] -eq 'partial') { $failed++ }
        if ($r['fromCache'] -eq $true) { $fromCache++ }
        if ([string]$r['dimensionsRun'] -match 'L2') { $l2++ }
        $scoreSum += [double]$r['riskScore']
    }
    $avg = 0.0
    if ($records.Count -gt 0) { $avg = [Math]::Round($scoreSum / $records.Count, 1) }

    $skippedReasons = @()
    foreach ($e in ($reasonMap.GetEnumerator() | Sort-Object -Property @{ Expression = { [int]$_.Value } } -Descending)) {
        $skippedReasons += [ordered]@{ reason = [string]$e.Key; count = [int]$e.Value }
    }

    $dimCoverage = @()
    foreach ($d in $Script:DimensionTable) {
        $covered = 0
        $hits = 0
        foreach ($r in $records) {
            $dv = $r['dimensions'][$d.Id]
            if ($dv -and $dv['ran'] -eq $true) {
                $covered++
                if (@($dv['issues']).Count -gt 0) { $hits++ }
            }
        }
        $rate = 0.0
        if ($covered -gt 0) { $rate = [Math]::Round(100.0 * $hits / $covered, 1) }
        $dimCoverage += [ordered]@{
            id = $d.Id; name = $d.Name; phase = $d.Phase
            covered = $covered; hits = $hits; hitRatePct = $rate
        }
    }

    $summary = [ordered]@{
        total          = $records.Count
        diagnosed      = $records.Count - $skipped
        skipped        = $skipped
        failedCount    = $failed
        riskCounts     = $riskCounts
        avgRiskScore   = $avg
        fromCache      = $fromCache
        l2Repos        = $l2
        skippedReasons = $skippedReasons
        dimensionCoverage = $dimCoverage
    }

    # dimensionLegend：让 agent 不必读源码就知道每个维度在查什么、什么情况算异常。
    # 任务书 5.2 明确要求，且与 HTML 的维度图例同源（HTML 从这里取，不另写一份）。
    $legend = @()
    foreach ($d in $Script:DimensionTable) {
        $legend += [ordered]@{
            id      = [string]$d.Id
            name    = [string]$d.Name
            level   = [string]$d.Phase
            badWhen = [string]$Script:DimensionBadWhen[$d.Id]
        }
    }

    # skipped.json：跳过项的独立产物（路径 + 原因 + 异常类型），agent 不必从
    # repositories 里筛 status=skipped。
    $skippedList = @()
    foreach ($r in $records) {
        if ($r['status'] -eq 'skipped') {
            $skippedList += [ordered]@{
                path   = [string]$r['path']
                reason = [string]$r['skipReason']
                kind   = [string]$r['repoKind']
            }
        }
    }

    return [ordered]@{
        meta         = $Meta
        summary      = $summary
        repositories = @($records.ToArray())
        dimensionLegend = @($legend)
        skipped      = @($skippedList)
    }
}

# JSON 导出：UTF-8 无 BOM（JSON 规范），键序稳定（ordered），深层结构不折叠。
# -MaxBytes > 0 时超出上限则把 repositories 分片到 repos-N.json，并在 meta
# 标记 truncated=true；绝不静默截断单仓库记录（任务书 5.2 大对象保护）。
function Export-JsonReport {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Model,
        [Parameter(Mandatory)][string]$Path,
        [long]$MaxBytes = 0
    )
    $enc = New-Object System.Text.UTF8Encoding($false)
    $json = ConvertTo-Json -InputObject $Model -Depth 16

    if ($MaxBytes -gt 0 -and ([System.Text.Encoding]::UTF8.GetByteCount($json)) -gt $MaxBytes) {
        # 分片：按仓库数对半切，直到每片都低于上限或单仓库一片仍超限（后者只告警不丢数据）
        $repos = @($Model['repositories'])
        $dir = Split-Path -Parent $Path
        $shardIndex = 0
        $shardMap = @()
        $chunkSize = [Math]::Max(1, [int][Math]::Ceiling($repos.Count / 2))
        $offset = 0
        while ($offset -lt $repos.Count) {
            $take = [Math]::Min($chunkSize, $repos.Count - $offset)
            $shardIndex++
            $shardRepos = @($repos[$offset..($offset + $take - 1)])
            $shardModel = [ordered]@{ meta = $Model['meta']; summary = $Model['summary']; repositories = $shardRepos }
            if ($Model.Contains('dimensionLegend')) { $shardModel['dimensionLegend'] = $Model['dimensionLegend'] }
            $shardPath = Join-Path $dir ("repos-{0}.json" -f $shardIndex)
            $shardJson = ConvertTo-Json -InputObject $shardModel -Depth 16
            [System.IO.File]::WriteAllText($shardPath, $shardJson, $enc)
            $shardMap += [ordered]@{
                file  = [System.IO.Path]::GetFileName($shardPath)
                count = $take
                bytes = [System.Text.Encoding]::UTF8.GetByteCount($shardJson)
            }
            $offset += $take
            if ($shardIndex -ge 50) { break }
        }
        # 主文件只留 meta + summary + 分片索引，避免重复存两份全量
        $Model['meta']['truncated'] = $true
        $Model['meta']['jsonShards'] = @($shardMap)
        $Model['repositories'] = @()
        $json = ConvertTo-Json -InputObject $Model -Depth 16
        [System.IO.File]::WriteAllText($Path, $json, $enc)
        Write-Log -Message ("results.json 超过 MaxJsonBytes=$MaxBytes，已分片为 $($shardMap.Count) 个 repos-N.json（meta.truncated=true）") -Level 'Warn' -Scope 'export'
        return
    }

    [System.IO.File]::WriteAllText($Path, $json, $enc)
}

# skipped.json：跳过项独立产物，避免 agent 为拿几条跳过原因而加载整个 results。
function Export-SkippedJson {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Model,
        [Parameter(Mandatory)][string]$Path
    )
    $payload = [ordered]@{
        schemaVersion = $Script:SchemaVersion
        generatedAt   = [string]$Model['meta']['generatedAt']
        scriptVersion = [string]$Model['meta']['scriptVersion']
        total         = @($Model['skipped']).Count
        skipped       = @($Model['skipped'])
    }
    $json = ConvertTo-Json -InputObject $payload -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# 说明：HTML 渲染已迁移到 render/ 子系统的 Python 渲染器（任务书 DB-5/DB-6）。
# 这里只保留一个显式失败桩：任何试图从 PowerShell 侧拼 HTML 的旧调用都会得到
# 明确错误，而不是悄悄产出一份"和模板不一致"的第二版报告（S-2 无旁路）。
function Export-HtmlReport {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Model,
        [Parameter(Mandatory)][string]$Path
    )
    throw ('Export-HtmlReport 已停用：人面报告只能由 render/render_report.py 生成（task 5.3 / S-2）。' +
           '请调用 render/Invoke-HtmlReport.ps1，或跑 git-health.ps1 的默认流程。')
}

# ============================================================================
# 8. 并发调度
# ============================================================================

# 有界并发诊断。默认 Runspace 池（PS 5.1/7 通用）；PS7 下可切 ForEach-Object -Parallel。
# 构造一条“明确跳过”的结果，绝不留全空记录（P1：Runspace 块级 catch 的静默丢数据）
function New-SkippedResult {
    param([Parameter(Mandatory)][pscustomobject]$Repo, [string]$Reason)
    $r = New-RepoResult
    $r['RepoPath'] = $Repo.RepoRoot
    $r['RepoRoot'] = $Repo.RepoRoot
    $r['RepoKind'] = $Repo.RepoKind
    $r['Skipped'] = $true
    $r['SkipReason'] = Limit-Text $Reason
    return $r
}

# 熔断判据：该仓库所有维度都失败（而不是“有点问题”）
function Test-AllDimsFailed {
    param([System.Collections.IDictionary]$Result)
    if ($null -eq $Result) { return $false }
    if ($Result['Skipped'] -eq $true) { return $true }
    $total = [int]$Result['DimTotal']
    $fail = [int]$Result['DimFailCount']
    return ($total -gt 0 -and $fail -ge $total)
}

# 有界并发诊断：Runspace 池 + 共享工作队列（唯一并发实现，P0-0 已删除 ForEach-Object -Parallel）。
# 主线程 BeginInvoke + 轮询：既能刷新进度（性能 10），又能实时做熔断判定（P0-1）。
function Invoke-ParallelDiagnosis {
    param(
        [Parameter(Mandatory)][object[]]$Repos,
        [Parameter(Mandatory)][hashtable]$Config,
        [int]$MaxConcurrency
    )
    $results = New-Object System.Collections.Generic.List[object]
    if ($Repos.Count -eq 0) { return ,@() }

    $breaker = [int]$Config.CircuitBreakerThreshold
    if ($breaker -le 0) { $breaker = 5 }
    $showProgress = -not [bool]$Config.NoProgress

    # 全局限制并发 git 进程数 ≈ 核数（实测：无限流时 4 worker × 6 批命令会把 4 核打爆）
    if ($null -eq $Script:GitSemaphore) {
        $slots = [int]$Config.GitProcessSlots
        if ($slots -le 0) { $slots = [Math]::Max(8, [int]$MaxConcurrency * 6) }
        $Script:GitSemaphore = New-Object System.Threading.SemaphoreSlim($slots, $slots)
    }

    # ---- 单线程：语义最简单，熔断可做到逐仓库精确判定 ----
    if ($MaxConcurrency -le 1 -or $Repos.Count -eq 1) {
        $streak = 0
        $i = 0
        foreach ($repo in $Repos) {
            $res = $null
            try { $res = Invoke-RepoDiagnosis -Repo $repo -Config $Config }
            catch { $res = New-SkippedResult -Repo $repo -Reason "工作线程异常: $($_.Exception.Message)" }
            $results.Add($res)
            $i++
            if ($showProgress) {
                Write-Progress -Activity '仓库诊断' -Status "$i/$($Repos.Count) 已完成：$($repo.RepoRoot)" -PercentComplete ([Math]::Min(100, [int](100.0 * $i / $Repos.Count)))
            }
            if (Test-AllDimsFailed -Result $res) { $streak++ } else { $streak = 0 }
            if ($streak -ge $breaker) {
                for ($j = $i; $j -lt $Repos.Count; $j++) {
                    $results.Add((New-SkippedResult -Repo $Repos[$j] -Reason "熔断：连续 $streak 个仓库全部维度失败，已中止"))
                }
                Write-Log "熔断触发：连续 $streak 个仓库全部维度失败，请检查 Git 环境（版本/凭据/权限）" 'Error'
                break
            }
        }
        if ($showProgress) { try { Write-Progress -Activity '仓库诊断' -Completed } catch { } }
        return ,$results.ToArray()
    }

    # ---- Runspace 池 + 共享队列 ----
    $n = [Math]::Min($MaxConcurrency, $Repos.Count)
    $queue = New-Object System.Collections.Concurrent.ConcurrentQueue[object]
    foreach ($repo in $Repos) { $queue.Enqueue($repo) }
    $outQueue = New-Object System.Collections.Concurrent.ConcurrentQueue[object]
    $state = [hashtable]::Synchronized(@{ Stop = $false; Streak = 0; Breaker = $breaker })

    $scriptPath = $PSCommandPath
    if ([string]::IsNullOrEmpty($scriptPath)) { $scriptPath = $MyInvocation.MyCommand.Path }

    # 单引号 here-string：不做插值，原样把内核 dot-source 进 Runspace
    $workBody = @'
param($KernelPath, $Queue, $OutQueue, $Cfg, $State, $Breaker)
$null = . $KernelPath -LibraryMode
$Script:GitSemaphore = $Cfg['GitSemaphore']
while (-not [bool]$State['Stop']) {
    $repo = $null
    if (-not $Queue.TryDequeue([ref]$repo)) { break }
    if ($null -eq $repo) { break }
    $res = $null
    try {
        $res = Invoke-RepoDiagnosis -Repo $repo -Config $Cfg
    } catch {
        $res = New-SkippedResult -Repo $repo -Reason ("工作线程异常: " + $_.Exception.Message)
    }
    $OutQueue.Enqueue($res)
    if (Test-AllDimsFailed -Result $res) {
        $State['Streak'] = [int]$State['Streak'] + 1
        if ([int]$State['Streak'] -ge $Breaker) { $State['Stop'] = $true }
    } else {
        $State['Streak'] = 0
    }
}
'@

    $runspaces = New-Object System.Collections.Generic.List[object]
    $shells = New-Object System.Collections.Generic.List[object]
    $asyncs = New-Object System.Collections.Generic.List[object]
    try {
        for ($i = 0; $i -lt $n; $i++) {
            $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($host)
            $rs.Open()
            $runspaces.Add($rs)
            $ps = [System.Management.Automation.PowerShell]::Create()
            $ps.Runspace = $rs
            $null = $ps.AddScript($workBody)
            $null = $ps.AddArgument($scriptPath)
            $null = $ps.AddArgument($queue)
            $null = $ps.AddArgument($outQueue)
            $Config['GitSemaphore'] = $Script:GitSemaphore
            $null = $ps.AddArgument($Config)
            $null = $ps.AddArgument($state)
            $null = $ps.AddArgument($breaker)
            $shells.Add($ps)
        }

        foreach ($ps in $shells) { $asyncs.Add($ps.BeginInvoke()) }

        $total = $Repos.Count
        while ($true) {
            $item = $null
            while ($outQueue.TryDequeue([ref]$item)) { if ($null -ne $item) { $results.Add($item) } }

            $allDone = $true
            foreach ($a in $asyncs) {
                if (-not $a.IsCompleted) { $allDone = $false; break }
            }
            if ($allDone) {
                while ($outQueue.TryDequeue([ref]$item)) { if ($null -ne $item) { $results.Add($item) } }
                break
            }
            if ($showProgress) {
                $pct = [Math]::Min(100, [int](100.0 * $results.Count / $total))
                Write-Progress -Activity '仓库诊断' -Status "$($results.Count)/$total 已完成（并发 $n）" -PercentComplete $pct
            }
            Start-Sleep -Milliseconds 120
        }
        if ($showProgress) { try { Write-Progress -Activity '仓库诊断' -Completed } catch { } }

        # 回收 worker 异常（不静默吞掉）
        for ($i = 0; $i -lt $shells.Count; $i++) {
            try { $null = $shells[$i].EndInvoke($asyncs[$i]) }
            catch { Write-Log "并发诊断块异常：$($_.Exception.Message)" 'Warn' }
        }
    } finally {
        foreach ($ps in $shells) { try { $ps.Dispose() } catch { } }
        foreach ($rs in $runspaces) { try { $rs.Close() } catch { } }
    }

    # 熔断留下的未处理仓库：显式标注原因，绝不静默消失
    $leftover = $null
    while ($queue.TryDequeue([ref]$leftover)) {
        if ($null -ne $leftover) {
            $results.Add((New-SkippedResult -Repo $leftover -Reason "熔断：连续 $breaker 个仓库全部维度失败，已中止"))
        }
    }

    return ,$results.ToArray()
}

# ============================================================================
# 9. 主流程
# ============================================================================

# ---------------------------------------------------------------------------
# 增量缓存（性能 9）：RepoRoot → HEAD sha + .git/index mtime + 上次结果。
# 二次扫描时 HEAD 与 index 都没变的 Low 风险仓库直接复用，不做任何 git 子进程。
# 约束：-L2 / -CheckRemoteHead / -NoCache 时绝不走缓存。
# ---------------------------------------------------------------------------
function Get-CacheStorePath {
    $base = $env:LOCALAPPDATA
    if ([string]::IsNullOrEmpty($base)) { $base = $env:TEMP }
    return (Join-Path (Join-Path $base 'GitHealthCache') 'index.json')
}

function Read-CacheStore {
    param([string]$Path)
    $entries = @{}
    if ([string]::IsNullOrEmpty($Path)) { return $entries }
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $entries }
        $txt = [System.IO.File]::ReadAllText($Path)
        if ([string]::IsNullOrWhiteSpace($txt)) { return $entries }
        $obj = $txt | ConvertFrom-Json
        if ($null -eq $obj) { return $entries }
        $p = $obj.PSObject.Properties['entries']
        if ($null -eq $p -or $null -eq $p.Value) { return $entries }
        foreach ($ep in $p.Value.PSObject.Properties) { $entries[$ep.Name] = $ep.Value }
    } catch { }
    return $entries
}

function Write-CacheStore {
    param([string]$Path, [hashtable]$Entries)
    try {
        $dir = [System.IO.Path]::GetDirectoryName($Path)
        if (-not [string]::IsNullOrEmpty($dir) -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $obj = [ordered]@{ version = 1; updated = (Get-Date).ToString('s'); entries = $Entries }
        $json = $obj | ConvertTo-Json -Depth 6 -Compress
        [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-Log "写入增量缓存失败：$($_.Exception.Message)" 'Warn'
    }
}

# 无子进程指纹：直接读 .git/HEAD 与所引用 ref 文件；packed-refs 等场景返回 $null（宁可不缓存）
function Get-RepoFingerprint {
    param([Parameter(Mandatory)][pscustomobject]$Repo)
    $gitDir = Resolve-GitDir -Repo $Repo
    $head = $null
    try {
        $headFile = Join-Path $gitDir 'HEAD'
        if (Test-Path -LiteralPath $headFile -PathType Leaf) {
            $c = ([System.IO.File]::ReadAllText($headFile)).Trim()
            if ($c -match '^ref:\s*(.+)$') {
                $refPath = Join-Path $gitDir $Matches[1]
                if (Test-Path -LiteralPath $refPath -PathType Leaf) {
                    $head = ([System.IO.File]::ReadAllText($refPath)).Trim()
                }
            } elseif ($c -match '^[0-9a-f]{40,64}$') {
                $head = $c
            }
        }
    } catch { }
    if ([string]::IsNullOrEmpty($head)) { return $null }

    $ticks = [long]0
    try {
        $idx = Join-Path $gitDir 'index'
        if (Test-Path -LiteralPath $idx -PathType Leaf) {
            $ticks = (Get-Item -LiteralPath $idx).LastWriteTimeUtc.Ticks
        }
    } catch { }
    return [pscustomobject]@{ Head = $head; IndexTicks = $ticks }
}

function Test-CacheHit {
    param($Entry, $Fingerprint, [hashtable]$Config)
    if ($null -eq $Entry -or $null -eq $Fingerprint) { return $false }
    if ([bool]$Config.L2) { return $false }
    if ([bool]$Config.CheckRemoteHead) { return $false }
    try {
        if ([string]$Entry.Level -ne 'Low') { return $false }
        if ([string]$Entry.Head -ne [string]$Fingerprint.Head) { return $false }
        if ([long]$Entry.IndexTicks -ne [long]$Fingerprint.IndexTicks) { return $false }
    } catch { return $false }
    return $true
}

function ConvertFrom-CacheEntry {
    param($Entry, [pscustomobject]$Repo)
    $row = New-RepoResult
    $row['RepoPath'] = $Repo.RepoRoot
    $row['RepoRoot'] = $Repo.RepoRoot
    $row['RepoKind'] = $Repo.RepoKind
    $cached = $null
    try { $cached = $Entry.Row } catch { }
    if ($null -ne $cached) {
        foreach ($k in @($row.Keys)) {
            $p = $null
            try { $p = $cached.PSObject.Properties[$k] } catch { }
            if ($null -ne $p) { $row[$k] = $p.Value }
        }
    }
    $row['FromCache'] = $true
    $row['DimensionsRun'] = 'L1(cache)'
    $row['ElapsedMs'] = 0
    return $row
}

function Main {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param()
    $runStartedAt = Get-Date

    # Format 归一：All 是任务书约定的兼容别名，语义等同 Both（JSON + HTML 全出）
    if ($Format -eq 'All') { $Format = 'Both' }
    $Script:ConsoleQuiet = [bool]$Quiet
    if ($Quiet) { $NoProgress = [switch]$true }
    if ($NoL2OnHighRisk) { }

    Write-Console -Kind Banner -Text ""
    Write-Console -Kind Banner -Text "================================================================" -Color Cyan
    Write-Console -Kind Banner -Text "  Git 仓库健康诊断  v$Script:Version（机器面 JSON / 人面 report.html）" -Color Cyan
    Write-Console -Kind Banner -Text "================================================================" -Color Cyan

    # ---- G5：先解析 runtime 落点（日志/报告/隔离区/缓存唯一根）----
    $Script:Runtime = Resolve-GitHealthRuntime
    if ($Script:Runtime.Degraded) {
        Write-Warning "[G5] skill 包内 runtime/ 不可写，已整体降级到 $($Script:Runtime.Root)（$($Script:Runtime.Reason)）"
    }

    # ---- G1：初始化日志（必须早于任何 Write-Log，否则早期告警丢失）----
    $null = Initialize-Logging -Kind 'audit' -LogDir $LogDir -LogFile $LogFile -NoLogFile:$NoLogFile -LogVerbose:$LogVerbose -LogLevel $LogLevel -MaxLogMB $MaxLogMB -KeepLogs $KeepLogs -NoLog:$NoLog
    if ($Script:LogState -and $Script:LogState.Enabled) {
        Write-Console -Kind Banner -Text "  日志: $($Script:LogState.Path)" -Color DarkGray
    }

    # ---- 0. 前置校验 + 能力探测（P0-1 / 双栈差异，全部运行时分流）----
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Console -Kind Error -Text "[ERROR] 未找到 git，请先安装 Git CLI 并加入 PATH。" -Color Red
        Write-Log -Message "未找到 git，前置校验失败" -Level 'Error' -Scope 'bootstrap'
        Write-LogRunEnd -ExitCode 1 -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
        exit 1
    }
    Initialize-GitCapabilities
    foreach ($line in $Script:RuntimeBanner) { Write-Console -Kind Banner -Text "  $line" -Color DarkCyan }
    if (-not $Script:GitSupportsNoOptionalLocks) {
        Write-Log -Message "当前 Git < 2.15，不注入 --no-optional-locks；仍以 GIT_OPTIONAL_LOCKS=0 防污染" -Level 'Warn' -Scope 'bootstrap'
    }
    if (-not $Script:GitSupportsLongPaths) {
        Write-Log -Message "Windows PowerShell 5.1 不支持 >260 长路径，深路径仓库可能漏扫" -Level 'Warn' -Scope 'bootstrap'
    }
    Write-Console -Kind Banner -Text "Git 可执行文件: $Script:GitExe"

    # ---- 1. 构建运行配置 ----
    $maxConcurrency = $MaxConcurrency
    if ($maxConcurrency -le 0) {
        $cpu = [int]$env:NUMBER_OF_PROCESSORS
        if ($cpu -le 0) { $cpu = 4 }
        $maxConcurrency = [Math]::Min(4, $cpu)
    }

    $excludeDirs = @($ExcludeDir)
    if (-not $NoDefaultExcludes) {
        $defaultExcludes = @(
            '.git',
            'node_modules', 'bower_components', '.pnpm-store', '.yarn',
            'WindowsApps', 'WinSxS', '$Recycle.Bin', 'System Volume Information',
            '$WinREAgent', '$SysReset', 'Config.Msi', 'Recovery',
            '.gradle', '.nuget', 'NuGet', 'venv', '.venv', '__pycache__', '.tox',
            '.mypy_cache', '.pytest_cache', 'AppData'
        )
        foreach ($d in $defaultExcludes) { if ($excludeDirs -notcontains $d) { $excludeDirs += $d } }
    }

    # 报告目录：默认移出被扫描盘（P0-5），且必须"先建目录再取绝对路径"，
    # 否则 Resolve-Path 返回 null → 排除逻辑实际失效。
    $outDir = $OutDir
    if ([string]::IsNullOrEmpty($outDir)) {
        # 任务书 4.4：报告默认落 runtime/reports（与日志同根，且强制加入扫描排除）
        $outDir = $Script:Runtime.Reports
        if ([string]::IsNullOrEmpty($outDir)) { $outDir = Join-Path $env:TEMP 'GitHealthReport' }
    }
    $outDirAbs = [System.IO.Path]::GetFullPath($outDir)
    if (-not (Test-Path -LiteralPath $outDirAbs)) {
        $null = New-Item -ItemType Directory -Path $outDirAbs -Force -ErrorAction SilentlyContinue
    }

    $config = @{
        TimeoutSec             = $TimeoutSec
        RepoTimeoutSec         = $RepoTimeoutSec
        FsckTimeoutSec         = $FsckTimeoutSec
        RemoteTimeoutSec       = $RemoteTimeoutSec
        CheckRemoteHead        = [bool]$CheckRemoteHead
        CircuitBreakerThreshold = $CircuitBreakerThreshold
        GitProcessSlots        = $GitProcessSlots
        MaxDepth               = $MaxDepth
        MaxConcurrency         = $maxConcurrency
        MaxScanDirs            = $MaxScanDirs
        ExcludeDir             = $excludeDirs
        ExcludePrefixes        = @()
        FollowLinks            = [bool]$FollowLinks
        L2                     = [bool]$L2
        L2OnHighRisk           = ([bool]$L2OnHighRisk -and -not [bool]$NoL2OnHighRisk)
        ZombieDays             = $ZombieDays
        StaleDays              = $StaleDays
        LargeBlobMB            = $LargeBlobMB
        HotspotCommits         = $HotspotCommits
        SecretScanFiles        = $SecretScanFiles
        SecretScanHistory      = $SecretScanHistory
        OutDir                 = $outDirAbs
        Format                 = $Format
        NoProgress             = [bool]$NoProgress
        Cache                  = (-not [bool]$NoCache)
        Debug                  = $false
    }
    # ---- 路径前缀排除必须在发现阶段就生效 ----
    # 报告目录（OutDir）与日志目录（logs/）一旦落在被扫描根之下，若不剪枝，
    # 发现阶段会把它们当普通目录遍历，日志/报告下次被当内容扫 → 自我繁殖。
    $discoveryPrefixes = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrEmpty($outDirAbs)) { $discoveryPrefixes.Add($outDirAbs) }
    # 任务书 4.4 红线：runtime/ 与 %LOCALAPPDATA%\GitHealth\ 强制排除，
    # 否则报告与日志会被下一次扫描当成内容自我繁殖。
    if ($null -ne $Script:Runtime -and -not [string]::IsNullOrEmpty($Script:Runtime.Root)) {
        $discoveryPrefixes.Add([System.IO.Path]::GetFullPath($Script:Runtime.Root))
    }
    if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
        $discoveryPrefixes.Add([System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'GitHealth')))
    }
    if ($Script:LogState -and $Script:LogState.Enabled -and -not [string]::IsNullOrEmpty($Script:LogState.Dir)) {
        $discoveryPrefixes.Add([System.IO.Path]::GetFullPath($Script:LogState.Dir))
    }
    if ($ExcludePath -and $ExcludePath.Count -gt 0) {
        foreach ($ep in $ExcludePath) { if (-not [string]::IsNullOrWhiteSpace($ep)) { $discoveryPrefixes.Add($ep) } }
    }
    $config['ExcludePrefixes'] = @($discoveryPrefixes.ToArray())
    $script:Config = $config

    # ---- 2. 确定扫描根 ----
    $roots = @()
    if ($ScanPath -and $ScanPath.Count -gt 0) {
        $roots = @($ScanPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    } else {
        $roots = Get-LocalDiskRoots
    }
    if ($roots.Count -eq 0) {
        Write-Console -Kind Error -Text "[ERROR] 没有可用的扫描根。" -Color Red
        Write-Log -Message "没有可用的扫描根" -Level 'Error' -Scope 'discovery'
        Write-LogRunEnd -ExitCode 1 -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
        exit 1
    }
    Write-Console -Kind Banner -Text ("扫描根: {0} 个（明细见 meta.roots）" -f $roots.Count)
    Write-Console -Kind Banner -Text "报告目录: $outDirAbs"

    # ---- 3. 全盘发现 ----
    $allRepos = New-Object System.Collections.Generic.List[object]
    $allSkipped = New-Object System.Collections.Generic.List[object]
    $discoveryTruncated = $false
    $totalScannedDirs = 0
    $validRoots = 0
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root -ErrorAction SilentlyContinue)) {
            Write-Log "扫描根不存在，跳过: $root" 'Warn'
            continue
        }
        $validRoots++
        $found = Get-GitReposFromRoot -Root $root -Config $config
        Write-Log -Message ("发现根 {0}：{1} 个仓库 / 遍历 {2} 个目录 / 截断={3}" -f $root, $found.Repos.Count, $found.ScannedDirs, [bool]$found.Truncated) -Level 'Debug' -Scope 'discovery'
        foreach ($repo in $found.Repos) { $allRepos.Add($repo) }
        foreach ($sk in $found.Skipped) { $allSkipped.Add($sk) }
        $totalScannedDirs += [int]$found.ScannedDirs
        if ([bool]$found.Truncated) { $discoveryTruncated = $true }
    }
    # 前置失败必须显式退出（P1）：所有扫描根都不存在时，安静产出空报告会误导使用者。
    if ($validRoots -eq 0) {
        Write-Console -Kind Error -Text "[ERROR] 没有任何可访问的扫描根，已中止（明细见日志）。" -Color Red
        Write-Log -Message ("没有任何可访问的扫描根：" + ($roots -join ', ')) -Level 'Error' -Scope 'discovery'
        Write-LogRunEnd -ExitCode 1 -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
        exit 1
    }

    # ---- 去重（按 RepoRoot，忽略大小写）----
    $seen = @{}
    $uniqueRepos = New-Object System.Collections.Generic.List[object]
    foreach ($repo in $allRepos) {
        $key = $repo.RepoRoot.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $uniqueRepos.Add($repo)
    }

    # ---- 排除路径过滤（报告目录一定排除，避免自我繁殖式重复命中）----
    $excludePrefixes = @()
    if ($ExcludePath -and $ExcludePath.Count -gt 0) { $excludePrefixes += @($ExcludePath) }
    if (-not [string]::IsNullOrEmpty($outDirAbs)) { $excludePrefixes += $outDirAbs }
    # 任务书 4.4 红线：runtime/ 与 %LOCALAPPDATA%\GitHealth\ 同样强制排除，
    # 并写进 meta.excludedPaths（agent 与验收都要能确认这条生效）。
    if ($null -ne $Script:Runtime -and -not [string]::IsNullOrEmpty($Script:Runtime.Root)) {
        $excludePrefixes += [System.IO.Path]::GetFullPath($Script:Runtime.Root)
    }
    if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
        $excludePrefixes += [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'GitHealth'))
    }
    # G1 红线：日志目录若落在被扫描根之下，必须与报告目录同样排除，
    # 否则下次扫描把日志当内容 → 日志自我繁殖（任务书 4.1 硬约束）。
    if ($Script:LogState -and $Script:LogState.Enabled -and -not [string]::IsNullOrEmpty($Script:LogState.Dir)) {
        $excludePrefixes += [System.IO.Path]::GetFullPath($Script:LogState.Dir)
    }
    if ($excludePrefixes.Count -gt 0) {
        $before = $uniqueRepos.Count
        $filtered = New-Object System.Collections.Generic.List[object]
        foreach ($repo in $uniqueRepos) {
            $excluded = $false
            foreach ($p in $excludePrefixes) {
                if ([string]::IsNullOrEmpty($p)) { continue }
                if ($repo.RepoRoot.ToLowerInvariant().StartsWith(([string]$p).ToLowerInvariant())) { $excluded = $true; break }
            }
            if (-not $excluded) { $filtered.Add($repo) }
        }
        $uniqueRepos = $filtered
        if ($before -ne $uniqueRepos.Count) {
            Write-Log -Message ("排除 {0} 个位于排除路径（OutDir/runtime/LOCALAPPDATA）的仓库" -f ($before - $uniqueRepos.Count)) -Level 'Info' -Scope 'discovery'
        }
    }

    Write-Console -Text ("发现: 扫描 {0} 个根 / 待诊断 {1} 个仓库 / 遍历 {2} 个目录" -f $roots.Count, $uniqueRepos.Count, $totalScannedDirs) -Color Green
    if ($uniqueRepos.Count -eq 0) {
        Write-Console -Text "没有需要诊断的仓库，退出。"
        Write-LogRunEnd -ExitCode 0 -Repos 0 -Skipped 0 -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds
        return
    }

    # ---- 4. 增量缓存预检（性能 9）----
    $cachePath = $null
    $cacheStore = $null
    $fingerprints = @{}
    $toDiagnose = New-Object System.Collections.Generic.List[object]
    $cachedResults = New-Object System.Collections.Generic.List[object]

    if ([bool]$config.Cache) {
        $cachePath = Get-CacheStorePath
        $cacheStore = Read-CacheStore -Path $cachePath
    }

    foreach ($repo in $uniqueRepos) {
        $key = $repo.RepoRoot.ToLowerInvariant()
        $fp = Get-RepoFingerprint -Repo $repo
        $fingerprints[$key] = $fp
        if ($null -ne $cacheStore -and $cacheStore.ContainsKey($key)) {
            $entry = $cacheStore[$key]
            if (Test-CacheHit -Entry $entry -Fingerprint $fp -Config $config) {
                $cachedResults.Add((ConvertFrom-CacheEntry -Entry $entry -Repo $repo))
                continue
            }
        }
        $toDiagnose.Add($repo)
    }
    if ($cachedResults.Count -gt 0) {
        Write-Log -Message ("缓存命中 {0} 个仓库（HEAD 与 index 未变），实际诊断 {1} 个" -f $cachedResults.Count, $toDiagnose.Count) -Level 'Info' -Scope 'diag'
    }

    # ---- 5. 并发诊断 ----
    $diagStart = Get-Date
    $freshResults = @()
    if ($toDiagnose.Count -gt 0) {
        Write-Console -Text ("诊断: {0} 个仓库待跑（并发 {1}，单命令超时 {2}s）" -f $toDiagnose.Count, $maxConcurrency, $TimeoutSec) -Color Cyan
        $freshResults = Invoke-ParallelDiagnosis -Repos @($toDiagnose.ToArray()) -Config $config -MaxConcurrency $maxConcurrency
    }
    $diagSec = [Math]::Round(((Get-Date) - $diagStart).TotalSeconds, 1)

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($c in $cachedResults) { $results.Add($c) }
    foreach ($f in @($freshResults)) { if ($null -ne $f) { $results.Add($f) } }

    foreach ($res in $results) {
        Write-Log -Message ("仓库诊断完成 {0}：risk={1} score={2} dims={3} ms={4} cache={5}" -f `
            [string]$res['RepoRoot'], [string]$res['RiskLevel'], [string]$res['RiskScore'], `
            [string]$res['DimensionsRun'], [string]$res['ElapsedMs'], [bool]$res['FromCache']) -Level 'Debug' -Scope 'diag'
    }

    # 稳定排序：同一份仓库集合多次扫描得到可 diff 的 JSON
    $sorted = @($results | Sort-Object -Property @{ Expression = { [string]$_.RepoRoot } })
    $results = New-Object System.Collections.Generic.List[object]
    foreach ($x in $sorted) { $results.Add($x) }

    # ---- 6. 熔断 / 全线失败判定：禁止安静产出空报告 ----
    $circuitTripped = $false
    $allFailed = ($results.Count -gt 0)
    foreach ($res in $results) {
        if ([string]$res['SkipReason'] -like '熔断*') { $circuitTripped = $true }
        if (-not (Test-AllDimsFailed -Result $res)) { $allFailed = $false }
    }

    # ---- 7. 统计 ----
    $high = @($results | Where-Object { $_['RiskLevel'] -eq 'High' })
    $medium = @($results | Where-Object { $_['RiskLevel'] -eq 'Medium' })
    $low = @($results | Where-Object { $_['RiskLevel'] -eq 'Low' })
    $skippedDiag = @($results | Where-Object { $_['Skipped'] -eq $true })

    Write-Console -Text ("诊断: 耗时 {0}s / 高危 {1} / 中危 {2} / 低危 {3} / 跳过 {4}" -f $diagSec, $high.Count, $medium.Count, $low.Count, $skippedDiag.Count) -Color Green

    # ---- 8. 构建报告模型（JSON 与 HTML 同源，一次生成）----
    $degradations = New-Object System.Collections.Generic.List[object]
    if (-not $Script:GitSupportsNoOptionalLocks) {
        $degradations.Add([ordered]@{ code = 'GIT_BELOW_2_15'; detail = "Git $($Script:GitVersionText) 低于 2.15，未注入 --no-optional-locks，仅靠 GIT_OPTIONAL_LOCKS=0 防污染" })
    }
    if (-not $Script:GitSupportsLongPaths) {
        $degradations.Add([ordered]@{ code = 'PS51_NO_LONGPATH'; detail = 'Windows PowerShell 5.1 不支持 >260 长路径：深路径仓库可能被跳过（SkipReason 含 PathTooLong）' })
    }
    if (-not [bool]$CheckRemoteHead) {
        $degradations.Add([ordered]@{ code = 'REMOTE_CHECK_OFF'; detail = 'D19 远程 HEAD 比对默认关闭（-CheckRemoteHead 开启），DefaultBranchDrift=NotChecked' })
    }
    if ($discoveryTruncated) {
        $degradations.Add([ordered]@{ code = 'DISCOVERY_TRUNCATED'; detail = "遍历目录数达到上限 $MaxScanDirs，报告不完整" })
    }
    if ($PSVersionTable.PSVersion.Major -lt 7) {
        $degradations.Add([ordered]@{ code = 'PS51_HOST'; detail = '当前宿主为 Windows PowerShell 5.1：启动更慢、长路径不可用；建议用 git-health.ps1 入口自动重入 pwsh 7' })
    }

    $dimensionsRun = 'L1'
    if ([bool]$L2 -or [bool]$config['L2OnHighRisk']) { $dimensionsRun = 'L1+L2' }

    $skippedPaths = New-Object System.Collections.Generic.List[object]
    foreach ($sk in $allSkipped) {
        $skippedPaths.Add([ordered]@{ path = [string]$sk.Path; reason = [string]$sk.Reason })
    }

    $totalSec = 0.0
    try { $totalSec = [Math]::Round(((Get-Date) - $runStartedAt).TotalSeconds, 1) } catch { $totalSec = $diagSec }

    $meta = [ordered]@{
        schemaVersion    = $Script:SchemaVersion
        scriptVersion    = $Script:Version
        generatedAt      = (Get-Date).ToString('s')
        startedAt        = $runStartedAt.ToString('s')
        elapsedSec       = $totalSec
        diagnoseSec      = $diagSec
        runtime          = [ordered]@{
            psVersion = $PSVersionTable.PSVersion.ToString()
            isPwsh    = ($PSVersionTable.PSVersion.Major -ge 7)
            longPaths = [bool]$Script:GitSupportsLongPaths
            encoding  = 'utf8BOM'
            os        = [string]$env:OS
        }
        git              = [ordered]@{
            version          = [string]$Script:GitVersionText
            major            = [int]$Script:GitVersionMajor
            minor            = [int]$Script:GitVersionMinor
            noOptionalLocks  = [bool]$Script:GitSupportsNoOptionalLocks
        }
        network          = [ordered]@{ remoteCheckEnabled = [bool]$CheckRemoteHead }
        roots            = @($roots)
        excludedDirNames = @($excludeDirs)
        excludedPaths    = @($excludePrefixes | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })
        logDir           = $(if ($Script:LogState -and $Script:LogState.Enabled) { [string]$Script:LogState.Dir } else { $null })
        logFile          = $(if ($Script:LogState -and $Script:LogState.Enabled) { [string]$Script:LogState.Path } else { $null })
        logDegraded      = [bool]($Script:LogState -and $Script:LogState.Degraded)
        logDisabled      = [bool]($null -eq $Script:LogState -or -not $Script:LogState.Enabled)
        runtimeDir       = $(if ($null -ne $Script:Runtime) { [string]$Script:Runtime.Root } else { $null })
        locationDegraded = [bool]($null -ne $Script:Runtime -and $Script:Runtime.Degraded)
        concurrency      = [int]$maxConcurrency
        dimensionsRun    = $dimensionsRun
        discovery        = [ordered]@{
            truncated   = [bool]$discoveryTruncated
            scannedDirs = [int]$totalScannedDirs
            maxScanDirs = [int]$MaxScanDirs
        }
        degradations    = @($degradations.ToArray())
        outDir          = $outDirAbs
        reportDir       = ''
        cacheEnabled    = (-not [bool]$NoCache)
        skippedPaths    = @($skippedPaths.ToArray())
    }

    $timestamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $reportDir = Join-Path $outDirAbs $timestamp
    if (-not $PSCmdlet.ShouldProcess($reportDir, '导出 Git 健康诊断报告')) {
        Write-Host "WhatIf：跳过报告导出（$reportDir）" -ForegroundColor Yellow
        $whatIfLine = [ordered]@{ format = 'WhatIf'; jsonPath = $null; htmlPath = $null; exitCode = 0; exitCodeReason = 'whatif' } | ConvertTo-Json -Depth 4 -Compress
        Write-Host $whatIfLine
        return
    }
    if (-not (Test-Path -LiteralPath $reportDir)) {
        $null = New-Item -ItemType Directory -Path $reportDir -Force
    }
    $meta['reportDir'] = $reportDir

    # 机器面（JSON）始终产出（DB-1）；人面默认开启，-NoHtml 或 -Format Json 才关闭。
    $jsonPath = Join-Path $reportDir 'report.json'
    $htmlPath = $null
    $effectiveHtml = ([bool]$Html -or $Format -ne 'Json')
    if ($NoHtml) { $effectiveHtml = $false }

    # ---- 退出码先定并写入机器面（HTML 页脚要如实显示）----
    $exitCode = 0
    $exitReason = 'ok'
    if ($circuitTripped) { $exitCode = 2; $exitReason = 'circuit-breaker' }
    elseif ($allFailed -and $results.Count -gt 0) { $exitCode = 2; $exitReason = 'all-dimensions-failed' }
    $meta['exitCode'] = [int]$exitCode
    $meta['exitCodeReason'] = [string]$exitReason

    # 任务书 3.2：status 三值穷尽，先落占位；渲染成功后按真实结果回填。
    $meta['htmlReport'] = [ordered]@{
        status              = 'skipped'
        reason              = $(if ($NoHtml) { 'user-disabled' } else { 'no-interpreter' })
        reasonDetail        = $null
        interpreter         = $null
        interpreterVersion  = $null
        engine              = $null
        durationMs          = $null
        templateFingerprint = $null
        artefact            = 'report.html'
    }
    if ($effectiveHtml) { $meta['htmlReport']['reason'] = $null }

    $model = Get-ReportModel -Results @($results.ToArray()) -Meta $meta

    Export-JsonReport -Model $model -Path $jsonPath -MaxBytes $MaxJsonBytes
    Write-Console -Text ("机器面: {0}" -f $jsonPath)
    # skipped.json：跳过项独立产物，与 results 同一数据源，不重算
    $skippedJsonPath = Join-Path $reportDir 'skipped.json'
    try {
        Export-SkippedJson -Model $model -Path $skippedJsonPath
    } catch {
        Write-Log -Message "skipped.json 导出失败：$($_.Exception.Message)" -Level 'Warn' -Scope 'export'
    }

    # 日志快照先进报告目录：渲染器只读 --report-dir，日志必须在这里有落点。
    $null = Copy-RunLogToReportDir -ReportDir $reportDir

    # ---- 渲染桥（唯一跨界点；best-effort，默认不改变退出码）----
    $render = $null
    if ($effectiveHtml) {
        try {
            $render = Invoke-HtmlReport -ReportDir $reportDir -RequireHtml:$RequireHtml -Python $Python -LogVerbose:$LogVerbose
        } catch {
            Write-Log -Message "渲染桥异常（-RequireHtml 升级）：$($_.Exception.Message)" -Level 'Warn' -Scope 'render'
            $render = [pscustomobject]@{
                Status = 'failed'; Reason = 'render-error'; ReasonDetail = $_.Exception.Message
                Interpreter = $null; Version = $null; Engine = $null; DurationMs = $null; Fingerprint = $null; Path = $null
            }
        }
        $meta['htmlReport'] = [ordered]@{
            status              = [string]$render.Status
            reason              = $(if ([string]::IsNullOrEmpty([string]$render.Reason)) { $null } else { [string]$render.Reason })
            reasonDetail        = $(if ([string]::IsNullOrEmpty([string]$render.ReasonDetail)) { $null } else { [string]$render.ReasonDetail })
            interpreter         = $render.Interpreter
            interpreterVersion  = $render.Version
            engine              = $render.Engine
            durationMs          = $render.DurationMs
            templateFingerprint = $render.Fingerprint
            artefact            = 'report.html'
        }
    }

    # -RequireHtml：只有"人面必须存在"的 CI 场景才把渲染失败升级为退出码 1（C5/A19）
    if ($RequireHtml -and $effectiveHtml -and ($null -eq $render -or [string]$render.Status -ne 'ok')) {
        if ($exitCode -eq 0) { $exitCode = 1; $exitReason = 'require-html-failed' }
    }
    $meta['exitCode'] = [int]$exitCode
    $meta['exitCodeReason'] = [string]$exitReason

    # 回填 htmlReport / exitCode 后重写机器面（UTF-8 无 BOM）
    $model['meta'] = $meta
    Export-JsonReport -Model $model -Path $jsonPath -MaxBytes $MaxJsonBytes
    if ($null -ne $render -and [string]$render.Status -eq 'ok') {
        $htmlPath = [string]$render.Path
    }
    if ($effectiveHtml) {
        if ($null -ne $render -and [string]$render.Status -eq 'ok') {
            Write-Console -Text ("人面: {0}" -f $htmlPath)
        } else {
            Write-Log -Message ("HTML 未生成：status={0} reason={1} detail={2}" -f $render.Status, $render.Reason, $render.ReasonDetail) -Level 'Warn' -Scope 'render'
            Write-Console -Text ("人面: 未生成（{0}）— 机器面完整，退出码不变（除 -RequireHtml）" -f $render.Reason)
        }
    } else {
        Write-Console -Text "人面: 已跳过（-NoHtml 或 -Format Json）"
    }
    if ($allSkipped.Count -gt 0) {
        Write-Log -Message ("跳过目录 {0} 项（已写入 meta.skippedPaths）" -f $allSkipped.Count) -Level 'Info' -Scope 'discovery'
    }

    # ---- 9. 更新增量缓存 ----
    if ($null -ne $cacheStore -and -not [string]::IsNullOrEmpty($cachePath)) {
        # 合并而不是覆盖：本次没扫到的仓库保留旧条目，否则“扫 A 盘 → 扫 B 盘”
        # 会把 A 盘的缓存整份清掉（实测会让下一次 A 盘扫描退化为全量冷扫）。
        $newEntries = @{}
        foreach ($k in $cacheStore.Keys) { $newEntries[$k] = $cacheStore[$k] }
        foreach ($res in $results) {
            if ($res['Skipped'] -eq $true) { continue }
            if ([string]$res['DimensionsRun'] -ne 'L1') { continue }
            $key = ([string]$res['RepoRoot']).ToLowerInvariant()
            $fp = $null
            if ($fingerprints.ContainsKey($key)) { $fp = $fingerprints[$key] }
            if ($null -eq $fp) { continue }
            $newEntries[$key] = [ordered]@{
                Head       = [string]$fp.Head
                IndexTicks = [long]$fp.IndexTicks
                Level      = [string]$res['RiskLevel']
                Row        = $res
            }
        }
        Write-CacheStore -Path $cachePath -Entries $newEntries
    }

    # ---- 10. 计数型完成行（R-1：控制台只有摘要，没有明细）----
    if ($discoveryTruncated) {
        Write-Log -Message "发现阶段达到 MaxScanDirs=$MaxScanDirs 上限，报告不完整（已写入 meta.discovery）" -Level 'Warn' -Scope 'discovery'
    }
    Write-Console -Text ("完成: 扫描 {0} / 成功 {1} / 跳过 {2} / 高危 {3}" -f `
        [int]$model['summary']['total'], [int]$model['summary']['diagnosed'], `
        [int]$model['summary']['skipped'], [int]($model['summary']['riskCounts']['High'])) -Color Green

    # ---- 11. stdout 末行 JSON 摘要 ----
    # 契约：人类可读输出全部先于摘要行，摘要行必须是 stdout 的**真正最后一行**。

    $finalSummary = $model['summary']
    $summaryLine = [ordered]@{
        format         = [string]$Format
        jsonPath       = $jsonPath
        htmlPath       = $htmlPath
        exitCode       = $exitCode
        exitCodeReason = $exitReason
        summary        = [ordered]@{
            total           = [int]$finalSummary['total']
            diagnosed       = [int]$finalSummary['diagnosed']
            skipped         = [int]$finalSummary['skipped']
            failedCount     = [int]$finalSummary['failedCount']
            riskCounts      = $finalSummary['riskCounts']
            avgRiskScore    = $finalSummary['avgRiskScore']
            fromCache       = [int]$finalSummary['fromCache']
            l2Repos         = [int]$finalSummary['l2Repos']
        }
    } | ConvertTo-Json -Depth 6 -Compress

    # 顺序硬约束：所有人类可读输出（含错误说明与 RUN_END）必须先于摘要行，
    # 摘要行必须是 stdout 的**真正最后一行**。原实现把 [ERROR] 与 RUN_END 写在
    # 摘要之后，导致退出码 2 时"末行是 JSON"的契约被打破（调用方解析失败）。
    if ($exitCode -ne 0) {
        if ($exitReason -eq 'circuit-breaker') {
            Write-Host "[ERROR] 熔断已触发：连续 $CircuitBreakerThreshold 个仓库全部维度失败，请检查 Git 环境后重跑。" -ForegroundColor Red
        } else {
            Write-Host "[ERROR] 所有仓库的全部维度均失败，报告无诊断价值，请检查 Git 环境（版本/凭据/权限）。" -ForegroundColor Red
        }
    }

    # run 结束行：无论成功/部分失败/熔断，都必须写一行供外部 agent 判成
    Write-LogRunEnd -ExitCode $exitCode -Repos $results.Count -Skipped $skippedDiag.Count -ElapsedSec ((Get-Date) - $runStartedAt).TotalSeconds

    # 摘要行：契约要求它是最后一行，故置于所有输出之后
    Write-Host $summaryLine

    if ($exitCode -ne 0) { exit $exitCode }
}

# ============================================================================
# 入口：库模式（Runspace 内 dot-source）只做能力探测，不执行主流程
# ============================================================================
if ($LibraryMode) {
    Initialize-GitCapabilities
} else {
    Main
}
