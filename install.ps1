# Agent-sync installer (Windows). Run: .\install.ps1 [-ForceMergeMemories]
# -ForceMergeMemories 现语义：对 zcode 与 codex memories 额外做一轮"更新传播"（repo 较新→覆盖；本地较新→保留），
# 默认仍只补缺失文件（只增不覆盖）。
param(
    [switch]$ForceMergeMemories
)
$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent $MyInvocation.MyCommand.Path
$Home2 = $HOME
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'

function Backup-IfExists($path) {
    if (Test-Path -LiteralPath $path) {
        $resolved=[IO.Path]::GetFullPath($path)
        if (-not $resolved.StartsWith([IO.Path]::GetFullPath($Home2).TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Backup path outside user profile' }
        Move-Item -LiteralPath $path -Destination "$path.backup-$ts"
        Write-Host "preserved=$path.backup-$ts; adoption=PENDING_REVIEW"
    }
}

Write-Host "== Agent-sync install from $Repo =="

# 1) Skills -> junction to repo checkout, for every agent that supports the SKILL.md standard
$skillsSrc = Join-Path $Repo 'zcode\skills'
foreach ($dst in @(
    (Join-Path $Home2 '.zcode\skills'),      # ZCode
    (Join-Path $Home2 '.codex\skills'),      # Codex
    (Join-Path $Home2 '.claude\skills'),     # Claude Code
    (Join-Path $Home2 '.cursor\skills'),     # Cursor
    (Join-Path $Home2 '.workbuddy\skills')   # WorkBuddy
)) {
    New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
    $item = Get-Item $dst -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType -eq 'Junction' -and $item.Target -eq $skillsSrc) {
        Write-Host "skills junction already OK: $dst"
    } else {
        Backup-IfExists $dst
        New-Item -ItemType Junction -Path $dst -Target $skillsSrc | Out-Null
        Write-Host "skills junction created: $dst"
    }
}

# 2) Unified global instructions -> each agent's global memory/instruction file
$agentsSrc = Join-Path $Repo 'global\AGENTS.md'
foreach ($pair in @(
    @('.codex\AGENTS.md', 'Codex'),
    @('.claude\CLAUDE.md', 'Claude Code'),
    @('.gemini\GEMINI.md', 'Gemini CLI'),
    @('.config\opencode\AGENTS.md', 'OpenCode'),
    @('.workbuddy\AGENTS.md', 'WorkBuddy')
)) {
    $dst = Join-Path $Home2 $pair[0]
    New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
    if ((Test-Path $dst) -and ((Get-FileHash $dst).Hash -ne (Get-FileHash $agentsSrc).Hash)) {
        Backup-IfExists $dst
    }
    Copy-Item $agentsSrc $dst -Force
    Write-Host "global instructions deployed to $($pair[1]) ($($pair[0]))"
}

# 3) ZCode memories: file-level add-missing (never overwrite existing local files).
# 2026-10-07 fix: was directory-level skip — new memory files inside existing project
# dirs never deployed even after pull. Same semantics as codex memories / workspace below.
$memSrc = Join-Path $Repo 'zcode\memories-projects'
$memDst = Join-Path $Home2 '.zcode\cli\memories\projects'
New-Item -ItemType Directory -Force -Path $memDst | Out-Null
robocopy $memSrc $memDst /E /XC /XN /XO /XD .git /NJH /NJS /NDL /NFL | Out-Null
$rc = $LASTEXITCODE
if ($rc -ge 8) { throw "robocopy failed: $rc" }
Write-Host "zcode memories merged (missing files only; existing files never overwritten)"
if ($ForceMergeMemories) {
    robocopy $memSrc $memDst /E /XO /XD .git /NJH /NJS /NDL /NFL | Out-Null
    $rc2 = $LASTEXITCODE
    if ($rc2 -ge 8) { throw "robocopy failed: $rc2" }
    Write-Host "zcode memories update pass done (-ForceMergeMemories: repo-newer files propagated)"
}

# 4) Codex memories: add missing files only (+ .git excluded — a nested repo must never cross either direction)
$cmSrc = Join-Path $Repo 'codex\memories'
$cmDst = Join-Path $Home2 '.codex\memories'
if (-not (Test-Path $cmDst)) {
    Copy-Item $cmSrc $cmDst -Recurse; Write-Host "codex memories installed"
} else {
    robocopy $cmSrc $cmDst /E /XC /XN /XO /XD .git /NJH /NJS /NDL /NFL | Out-Null
    $rc3 = $LASTEXITCODE
    if ($rc3 -ge 8) { throw "robocopy failed: $rc3" }
    Write-Host "codex memories merged (missing files only; existing files never overwritten)"
    if ($ForceMergeMemories) {
        robocopy $cmSrc $cmDst /E /XO /XD .git /NJH /NJS /NDL /NFL | Out-Null
        $rc4 = $LASTEXITCODE
        if ($rc4 -ge 8) { throw "robocopy failed: $rc4" }
        Write-Host "codex memories update pass done (-ForceMergeMemories: repo-newer files propagated)"
    }
}

# 5) Codex hooks.json (only if absent — hooks usually already configured locally)
$hooksDst = Join-Path $Home2 '.codex\hooks.json'
if (-not (Test-Path $hooksDst)) {
    Copy-Item (Join-Path $Repo 'codex\hooks.json') $hooksDst
    Write-Host "codex hooks.json installed"
} else { Write-Host "codex hooks.json exists, skipped" }

# 6) Workspace documents: add missing files (+ .git excluded)
$wsSrc = Join-Path $Repo 'projects\workspace-default'
$wsDst = Join-Path $Home2 '.zcode\workspace\default'
New-Item -ItemType Directory -Force -Path $wsDst | Out-Null
robocopy $wsSrc $wsDst /E /XC /XN /XO /XD .git /NJH /NJS /NDL /NFL | Out-Null
$rc5 = $LASTEXITCODE
if ($rc5 -ge 8) { throw "robocopy failed: $rc5" }
Write-Host "workspace documents merged (missing files only)"

# 7) Pre-push secret gate (SYN PRD 5.6) — direct git push is gated too; bypass only by deleting the hook
if (Test-Path (Join-Path $Repo '.git')) {
    Copy-Item (Join-Path $Repo 'lint\pre-push.sh') (Join-Path $Repo '.git\hooks\pre-push') -Force
    Write-Host "pre-push secret gate installed (.git/hooks/pre-push)"
}

# 8) One-command daily sync: asyn -> sync.ps1 -Action sync.
#    Deploy-copies into ~\bin (not PATH-into-repo) so repo re-cloning/relocation never breaks it.
$binDst = Join-Path $Home2 'bin'
New-Item -ItemType Directory -Force -Path $binDst | Out-Null
Copy-Item (Join-Path $Repo 'bin\asyn.cmd') (Join-Path $binDst 'asyn.cmd') -Force
Copy-Item (Join-Path $Repo 'bin\asyn') (Join-Path $binDst 'asyn') -Force
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not $userPath) { $userPath = '' }
if (($userPath -split ';') -notcontains $binDst) {
    [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ';' + $binDst), 'User')
    Write-Host "PATH updated: $binDst (new terminals only)"
} else {
    Write-Host "PATH already contains $binDst"
}
Write-Host "one-command sync ready: asyn  (cmd / PowerShell / Git Bash)"

Write-Host @"

== Manual steps required (contain secrets, NOT auto-applied) ==
 1. zcode\cli.config.template.json -> merge into ~\.zcode\cli\config.json
    (replace `$GITHUB_MCP_PAT / `$BAIDU_PAN_MCP_TOKEN with real values)
 2. codex\config.toml.template -> ~\.codex\config.toml
    (replace `$CODEX_BEARER_TOKEN with real value)
 3. MCP for other agents: .\setup-mcp.ps1 -Targets cursor,vscode,opencode,claude,workbuddy
 4. Local MCP servers: see codex\mcp-servers-setup\README.md
 5. WorkBuddy: skills are linked at ~\.workbuddy\skills; MCP structure is written by setup-mcp.ps1; restart WorkBuddy to reload skills
"@
