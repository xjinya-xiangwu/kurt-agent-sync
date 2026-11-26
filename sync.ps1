# Agent-sync daily sync. Usage: .\sync.ps1 -Action sync | pull | push | install-hooks | status | history | restore | open | doctor
# sync（默认，一键日同步）= push 全流程（收集 + 三道安全门 + commit/rebase/push）+ pull + install 部署。
# status/history/restore 是 v0.4 观测与回滚入口（Obsidian 版本历史启示）：status 读 ~/.agent-sync/sync-log.jsonl，
# history/restore 走 git 历史（asyn history <path> [-Patch]；asyn restore <path> <rev>）。
# open/doctor 是 M-S3 入口（sync-credentials-spec §5）：open = 解密 credentials/*.enc 填充各 agent 配置占位符；
#   doctor = L1密文/L2落位/L3端点/L4时效 四层体检。age 链（seal/keygen，M-S2）未初始化时以明确状态降级。
#   open 参数：-Agent <agent> -Only <id[,id]> -SkipPull；doctor 参数：-All（展开无落位端）-JsonOut（机器可读）。
# Push gate (SYN PRD v0.3 5.6 P0, Codex-side wrapper protections made permanent):
#   1) whitelist collection (replaces blanket add)  2) deny-path (private-layer boundary)
#   3) staged-diff secret scan (lint/secret-patterns.txt, shared with pre-push hook)
# Exit codes: 0 ok / 4 lock / 5 gate hit (SYN-E-LINT-001) / 1 other error.
param(
    [ValidateSet('sync','pull','push','install-hooks','status','history','restore','open','doctor')][string]$Action = 'sync',
    [string]$Path,
    [string]$Revision,
    [int]$Count = 10,
    [switch]$Patch,
    [string]$Agent,
    [string]$Only,
    [switch]$SkipPull,
    [switch]$All,
    [switch]$JsonOut
)
$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $Repo 'scripts/asset-merge.ps1')
. (Join-Path $Repo 'scripts/context-core.ps1')
$rc_ok = { if ($LASTEXITCODE -ge 8) { throw "robocopy failed: $LASTEXITCODE" } }

# path 映射：history/restore 接受本机路径（~/.zcode/...）或仓库路径（zcode/...），统一转仓库相对路径
$Pairs = @(
    @('zcode/memories-projects','.zcode/cli/memories/projects'),
    @('codex/memories','.codex/memories'),
    @('projects/workspace-default','.zcode/workspace/default')
)
function Convert-ToRepoPath([string]$P) {
    $p = $P -replace '\\','/'
    foreach ($pair in $Pairs) {
        if ($p -eq $pair[1] -or $p.StartsWith($pair[1] + '/')) { return $pair[0] + $p.Substring($pair[1].Length) }
    }
    return $p
}

# push 前 rebase：网络瞬断与真冲突必须分开报（2026-10-10 缺陷修复——此前一律报"远端分叉"，
# 网络失败也提示手工解决，误导处置）。判据：fetch 错误关键词=网络；.git/rebase-merge|rebase-apply
# 残留=rebase 中途冲突。两种情况本地提交都保留。
function Invoke-RebaseOrFail([string]$Repo) {
    # 2>&1 under $ErrorActionPreference='Stop' turns git's stderr into a terminating
    # error before our attribution logic runs; suppress locally, stringify records, restore.
    $prev=$ErrorActionPreference
    $ErrorActionPreference='Continue'
    try{
        $out = @(git -C $Repo pull --rebase 2>&1 | ForEach-Object { if($_ -is [System.Management.Automation.ErrorRecord]){$_.ToString()}else{$_} })
        $code=$LASTEXITCODE
    }finally{$ErrorActionPreference=$prev}
    if($code -eq 0){return}
    $text=($out | Out-String).Trim()
    if($text -match 'unable to access|Could not resolve host|Connection|timed out|SSL|Recv failure|reset'){
        throw "git pull --rebase 失败（网络瞬断）——本地提交保留，网络恢复后重跑 push 即可；输出：$text"
    }
    if((Test-Path (Join-Path $Repo '.git\rebase-merge')) -or (Test-Path (Join-Path $Repo '.git\rebase-apply'))){
        throw "git pull --rebase 冲突（远端分叉）——解决冲突后 'git rebase --continue' 再推；本地提交保留"
    }
    throw "git pull --rebase 失败——本地提交保留，请检查后重推；输出：$text"
}

# 一键部署尾段：拉平远端 + install（pull 与 sync 的公共出口；push 成功后 HEAD 已含远端，pull 为无害 no-op）
function Invoke-Deploy([string]$Repo) {
    git -C $Repo pull --ff-only
    if ($LASTEXITCODE -ne 0) { throw "git pull failed" }
    $deploy = Merge-AgentAssets -Repo $Repo -HomePath $HOME -Direction deploy
    $Log.pulled = $true
    $Log.auto_merged = @($Log.auto_merged) + @($deploy.auto_merged)
    $Log.keep_both = @($Log.keep_both) + @($deploy.keep_both)
    $Log.deferred = @($Log.deferred) + @($deploy.deferred)
    Sync-ContextPackets -Repo $Repo -Cache (Join-Path $HOME '.agent-sync/context-cache') -Direction deploy -Rules (Join-Path $Repo 'lint/secret-patterns.txt')
    & (Join-Path $Repo 'install.ps1')
    Write-Host ("[sync] deployed at {0} - skills/指令/memory/workspace 已就位" -f (git -C $Repo rev-parse --short HEAD))
}

# 内容级密钥扫描：读 lint/secret-patterns.txt（TAB 分隔 id/flag/ERE，与 pre-push 钩子共用单一事实源）。
# 只扫新增行（diff 中 ^+ 行）；allow_globs（*.enc/*.sha256/*.lock，密文与哈希按设计豁免）；命中输出只带打码前缀与长度，绝不回显原值。
function Invoke-SecretScan([string]$Repo, [string[]]$DiffArgs) {
    $patFile = Join-Path $Repo 'lint\secret-patterns.txt'
    if (-not (Test-Path $patFile)) { throw 'SECRET_SCANNER_RULES_MISSING: refusing publish' }
    $pats = @()
    foreach ($ln in [IO.File]::ReadAllLines($patFile)) {
        if ($ln -match '^\s*#' -or -not $ln.Trim()) { continue }
        $parts = $ln -split "`t", 3
        if ($parts.Count -lt 3) { continue }
        $expr = if ($parts[1] -eq 'i') { '(?i:' + $parts[2] + ')' } else { $parts[2] }
        $pats += @{ id = $parts[0]; rx = [regex]::new($expr) }
    }
    $allow = @('\.enc$', '\.sha256$', '\.lock$')
    $out = @(); $file = ''; $lineNo = 0
    foreach ($ln in (& git -C $Repo @DiffArgs)) {
        if ($ln -match '^\+\+\+ b/(.*)$') { $file = $Matches[1]; $lineNo = 0; continue }
        if ($ln -match '^@@ -\d+(?:,\d+)? \+(\d+)') { $lineNo = [int]$Matches[1] - 1; continue }
        if ($ln -notmatch '^\+') { continue }
        if ($ln -match '^\+\+\+') { continue }
        $lineNo++
        if ($allow | Where-Object { $file -match $_ }) { continue }
        $body = $ln.Substring(1)
        foreach ($p in $pats) {
            $m = $p.rx.Match($body)
            if ($m.Success) {
                $v = $m.Value
                $out += @{ file = $file; line = $lineNo; id = $p.id; len = $v.Length; masked = $v.Substring(0, [Math]::Min(4, $v.Length)) + '***' }
                break
            }
        }
    }
    # return WITHOUT comma: unroll into pipeline so caller's @() collects a FLAT array
    # (with comma, @() double-wraps: empty case yields @( @() ) -> Count=1 empty record)
    return $out
}

if ($Action -eq 'install-hooks') {
    if (-not (Test-Path (Join-Path $Repo '.git'))) { throw "not a git checkout: $Repo" }
    Copy-Item (Join-Path $Repo 'lint\pre-push.sh') (Join-Path $Repo '.git\hooks\pre-push') -Force
    Write-Host "pre-push secret gate installed (.git/hooks/pre-push)；紧急绕过只能删除该钩子（PRD 5.6，无 -NoLint 逃生口）"
    return
}

# ---- 只读动作：status / history（不取锁、不写日志）----
if ($Action -eq 'status') {
    $logPath = Join-Path $HOME '.agent-sync/sync-log.jsonl'
    if (Test-Path -LiteralPath $logPath) { Get-Content -LiteralPath $logPath -Tail $Count -Encoding UTF8 }
    else { Write-Host 'no sync log yet (首次 sync 后写入 ~/.agent-sync/sync-log.jsonl)' }
    return
}
if ($Action -eq 'history') {
    if (-not $Path) { throw 'HISTORY_PATH_REQUIRED: asyn history <path> [-Patch]（接受本机路径或仓库路径）' }
    $repoRel = Convert-ToRepoPath $Path
    $logArgs = @('log','--follow','--date=iso-local','--pretty=format:%h %ad %s')
    if ($Patch) { $logArgs += '-p' }
    $logArgs += @('--', $repoRel)
    $out = @(git -C $Repo @logArgs)
    if ($LASTEXITCODE -ne 0) { throw ("HISTORY_FAILED: " + ($out -join ' ')) }
    if ($out.Count -eq 0) { Write-Host "no git history for $repoRel（未被跟踪或从未提交）"; return }
    $out | ForEach-Object { Write-Host $_ }
    return
}

# ---- M-S3：凭证 open / doctor（独立入口，不走 push/pull 锁与日志；实现见 scripts/credentials.ps1）----
if ($Action -eq 'open' -or $Action -eq 'doctor') {
    . (Join-Path $Repo 'scripts/credentials.ps1')
    if ($Action -eq 'open') { $rc = Invoke-CredOpen -Repo $Repo -CredAgent $Agent -Only $Only -SkipPull:$SkipPull }
    else { $rc = Invoke-CredDoctor -Repo $Repo -All:$All -JsonOut:$JsonOut }
    exit ([int]($rc | Select-Object -Last 1))
}

# 每次变更型运行的观测档案（Obsidian sync log 启示）：finally 落一行 jsonl，asyn status 可回看。
$Log = @{ action=$Action; machine=$env:COMPUTERNAME; staged=0; pushed=$false; pulled=$false;
          auto_merged=@(); keep_both=@(); deferred=@(); conflicts=@(); head=$null; error=$null }
try {
    # R4：同机互斥锁（pull/push 并发会共用工作树互相踩）；10 分钟视为陈旧可清除
    $lock = Join-Path $Repo '.sync.lock'
    if (Test-Path $lock) {
        $age = (Get-Date) - (Get-Item $lock).LastWriteTime
        if ($age.TotalMinutes -gt 10) { Remove-Item $lock -Force }
        else { Write-Host "[blocked] 另一 sync 正在运行（.sync.lock，$([int]$age.TotalMinutes) 分钟）——ASP/SYN-E-LOCK-001 口径"; exit 4 }
    }
    New-Item -ItemType File -Path $lock -Force | Out-Null

    if ($Action -eq 'pull') {
        Invoke-Deploy $Repo
        return
    }

    if ($Action -eq 'restore') {
        if (-not $Path -or -not $Revision) { throw 'RESTORE_ARGS_REQUIRED: asyn restore <path> <revision>' }
        $repoRel = Convert-ToRepoPath $Path
        & git -C $Repo cat-file -e ("{0}:{1}" -f $Revision, $repoRel)
        if ($LASTEXITCODE -ne 0) { throw "RESTORE_TARGET_MISSING: $Revision`:$repoRel 不在 git 历史中" }
        & git -C $Repo checkout $Revision -- $repoRel
        if ($LASTEXITCODE -ne 0) { throw 'RESTORE_CHECKOUT_FAILED' }
        $repoFile = Join-Path $Repo ($repoRel -replace '/','\')
        $homeFile = $null
        foreach ($pair in $Pairs) {
            if ($repoRel -eq $pair[0] -or $repoRel.StartsWith($pair[0] + '/')) {
                $homeFile = Join-Path $HOME (($pair[1] + $repoRel.Substring($pair[0].Length)) -replace '/','\')
                break
            }
        }
        if ($homeFile) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $homeFile) | Out-Null
            Copy-Item -LiteralPath $repoFile -Destination $homeFile -Force
        }
        Write-Host ("restored {0} @ {1}{2}；重跑 asyn 即出货（旧版本仍在 git 历史里可再 restore）" -f $repoRel, $Revision, $(if ($homeFile) { ' + 本机副本' } else { '' }))
        return
    }

    # ---- push: collect local-newer artifacts back into the repo ----
    # /XO = exclude older: copy only new or locally-newer files (edits must ship; repo never regresses to stale local copies)
    # skills live inside the repo already (junction), nothing to collect.
    # /XD .git: a source dir that is itself a git repo (e.g. codex memory tool auto-init)
    # must never ship its .git — git add would record it as an embedded repo (gitlink),
    # which is how codex/memories broke (files never reached GitHub, pins drifted per machine).
    Sync-ContextPackets -Repo $Repo -Cache (Join-Path $HOME '.agent-sync/context-cache') -Direction collect -Rules (Join-Path $Repo 'lint/secret-patterns.txt')
    $collect = Merge-AgentAssets -Repo $Repo -HomePath $HOME -Direction collect
    $Log.auto_merged = @($collect.auto_merged); $Log.keep_both = @($collect.keep_both); $Log.deferred = @($collect.deferred)

    # ---- 安全门 1/3：白名单式收集（替代 git add -A）——只自动提交同步资产区 ----
    # tests/ 属跨端回归资产（两台机器跑同一套件），2026-10-11 起入白名单。
    # v0.5 (2026-10-17, P0-1): _arbitration/ 原文归档已移出仓库——冲突败方常是 L2 私有原文，
    # 入 git 即随远端外泄；仓库只收 arbitration-index.jsonl（key/ts/hash，无内容），
    # 本地归档在 ~/.agent-sync/arbitration/（"保败方"不变，"可追溯"不变）。
    $AllowPaths = @('zcode/memories-projects', 'codex/memories', 'zcode/skills',
                    'projects/workspace-default', 'projects/trusted-projects.md', 'broadcast', 'contexts', 'tests',
                    'arbitration-index.jsonl')
    $allowRx = '^(' + (($AllowPaths | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(/|$)'
    foreach ($p in $AllowPaths) {
        $fsPath = Join-Path $Repo ($p -replace '/', '\')
        if (Test-Path $fsPath) { git -C $Repo add -- $p }
    }
    $outside = @(git -C $Repo status --porcelain | Where-Object { $_.Length -gt 3 } | ForEach-Object { $_.Substring(3) } | Where-Object { $_ -notmatch $allowRx })
    if ($outside.Count -gt 0) {
        Write-Host ("[note] 白名单外改动 {0} 个未收集（属仓库代码/文档，手动 commit 才会发布）：{1}" -f $outside.Count, (($outside | Select-Object -First 5) -join ' | '))
    }
    $staged = @(git -C $Repo diff --cached --name-only)
    $Log.staged = $staged.Count
    if ($staged.Count -eq 0) {
        # 2026-10-09 fix: nothing new to collect does NOT mean nothing to push — an earlier
        # run may have committed but failed to push (network); retry the backlog instead of
        # early-returning and stranding it (recovery used to require a manual git push).
        $up = git -C $Repo rev-parse --verify -q '@{upstream}'
        if ($LASTEXITCODE -eq 0 -and $up) {
            $ahead = @(git -C $Repo log --oneline "$up..HEAD")
            if ($ahead.Count -gt 0) {
                Write-Host ("nothing new to collect - retrying backlog push ({0} unpushed commit(s))" -f $ahead.Count)
                Invoke-RebaseOrFail $Repo
                git -C $Repo push
                if ($LASTEXITCODE -ne 0) { throw "git push 失败（网络/远端拒绝）——本地提交保留，稍后重试" }
                $Log.pushed = $true
                Write-Host "backlog pushed."
                if ($Action -eq 'sync') { Invoke-Deploy $Repo }
                return
            }
        }
        Write-Host "nothing to push"
        if ($Action -eq 'sync') { Invoke-Deploy $Repo }
        return
    }

    # ---- 安全门 2/3：拒收路径（私人层/敏感形态，SIAE §4.0 数据边界）----
    # _arbitration 拦在入口：即使旧仓库残留或误加白名单，也不允许再随 commit 上行（v0.5 P0-1）。
    $denyRx = '(^|/)(private|secrets?|sessions?|archived[_-]?sessions?|node_modules|__pycache__|\.venv|\.asp|\.cache|_arbitration)(/|$)|\.(key|pem|pfx|p12|dec|sqlite|sqlite-shm|sqlite-wal|log)$|qrcode'
    $denied = @($staged | Where-Object { $_ -match $denyRx })
    if ($denied.Count -gt 0) {
        Write-Host "[blocked] 拒收路径命中，未提交："
        $denied | Select-Object -First 10 | ForEach-Object { Write-Host "  $_" }
        Write-Host "  处理：把误入内容移出同步区（工作层 W 才可同步）"
        exit 5
    }

    # ---- 安全门 3/3：内容级密钥扫描（staged 新增行；命中 exit 5 不提交）----
    $hits = @(Invoke-SecretScan -Repo $Repo -DiffArgs @('diff', '--cached', '-U0'))
    if ($hits.Count -gt 0) {
        Write-Host "[blocked] 密钥扫描命中 SYN-E-LINT-001，未提交（值已打码，不回显）："
        $hits | Select-Object -First 12 | ForEach-Object { Write-Host ("  {0}:{1}: {2} len={3}" -f $_.file, $_.line, $_.id, $_.len) }
        Write-Host '  处理：从源文件删除真实值后重跑 push；占位符（如 ${GITHUB_MCP_PAT}）不会命中'
        exit 5
    }

    git -C $Repo commit -m "sync: $(Get-Date -Format 'yyyy-MM-dd HH:mm') from $env:COMPUTERNAME"
    if ($LASTEXITCODE -ne 0) { throw 'git commit failed' }
    # R4：push 前先 rebase（远端可能已由另一台机器推进），失败即本地保留提交并提示，不再把后续 pull 卡死
    Invoke-RebaseOrFail $Repo
    git -C $Repo push
    if ($LASTEXITCODE -ne 0) { throw "git push 失败（网络/远端拒绝）——本地提交保留，稍后重试" }
    $Log.pushed = $true
    Write-Host "pushed."
    if ($Action -eq 'sync') { Invoke-Deploy $Repo }
}
catch {
    $Log.error = $_.Exception.Message
    throw
}
finally {
    Remove-Item (Join-Path $Repo '.sync.lock') -Force -ErrorAction SilentlyContinue
    try { $Log.head = (@(git -C $Repo rev-parse --short HEAD 2>$null) -join '') } catch { }
    $Log.ts = Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'
    $logPath = Join-Path $HOME '.agent-sync/sync-log.jsonl'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $logPath) | Out-Null
    $entry = [ordered]@{
        ts = $Log.ts; action = $Log.action; machine = $Log.machine
        staged = $Log.staged; pushed = $Log.pushed; pulled = $Log.pulled
        auto_merged = @($Log.auto_merged | Select-Object -First 20)
        keep_both = @($Log.keep_both | Select-Object -First 20)
        deferred = @($Log.deferred | Select-Object -First 20)
        conflicts = @($Log.conflicts | Select-Object -First 20)
        head = $Log.head; error = $Log.error
    }
    [IO.File]::AppendAllText($logPath, (($entry | ConvertTo-Json -Compress -Depth 4) + "`n"), (New-Object Text.UTF8Encoding($false)))
    Write-Host ("[sync] {0}: staged={1} pushed={2} pulled={3} auto_merged={4} keep_both={5} deferred={6} conflicts={7} head={8} log={9}" -f `
        $Log.action, $Log.staged, $Log.pushed, $Log.pulled, @($Log.auto_merged).Count, @($Log.keep_both).Count, @($Log.deferred).Count, @($Log.conflicts).Count, $Log.head, $logPath)
}
