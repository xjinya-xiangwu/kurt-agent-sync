# Read-only L1 probe. Never installs, changes config/memories, or claims runtime acceptance.
[CmdletBinding()]
param(
    [string]$Repo = (Split-Path -Parent $PSScriptRoot),
    [string]$HomePath = $HOME,
    [string]$CodexHome = '',
    [switch]$Offline,
    [string]$OutputPath = ''
)
$ErrorActionPreference = 'Stop'
$Repo = [IO.Path]::GetFullPath($Repo)
$HomePath = [IO.Path]::GetFullPath($HomePath)
$codexHomeSource = 'parameter'
if (-not $CodexHome) {
    if ($env:CODEX_HOME) { $CodexHome = $env:CODEX_HOME; $codexHomeSource = 'environment' }
    else { $CodexHome = Join-Path $HomePath '.codex'; $codexHomeSource = 'default' }
}
$CodexHome = [IO.Path]::GetFullPath($CodexHome)
if ($OutputPath) {
    $OutputPath = [IO.Path]::GetFullPath($OutputPath)
    $roots = @($CodexHome, $Repo)
    foreach ($name in @('.codex', '.agents', '.zcode', '.claude', '.cursor', '.gemini', '.kimi', '.config/opencode')) { $roots += Join-Path $HomePath $name }
    foreach ($root in $roots) {
        $root = [IO.Path]::GetFullPath($root).TrimEnd('\', '/')
        if ($OutputPath -eq $root -or $OutputPath.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Write local evidence outside the repository and active Agent directories'
        }
    }
    if (Test-Path -LiteralPath $OutputPath) { throw 'Evidence output already exists; choose a new filename' }
    # Reject reparse-point ancestors so an outside evidence path cannot write through
    # a junction/symlink into an active Agent directory.
    $ancestor = Split-Path -Parent $OutputPath
    while ($ancestor) {
        if (Test-Path -LiteralPath $ancestor) {
            $item = Get-Item -LiteralPath $ancestor -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Evidence output cannot traverse a junction or symlink' }
        }
        $parent = Split-Path -Parent $ancestor
        if ($parent -eq $ancestor) { break }
        $ancestor = $parent
    }
}
function Read-Git([string[]]$GitArgs) {
    $result = @(& git -C $Repo @GitArgs 2>$null)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect Git state; repository or reference unavailable' }
    return ($result -join "`n").Trim()
}
function Hash-OrMissing([string]$Path) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() }
    return $null
}
function Compare-Tree([string]$Source, [string]$Destination, [string]$Filter) {
    $checks = @()
    if (Test-Path -LiteralPath $Source -PathType Container) {
        $files = @(Get-ChildItem -LiteralPath $Source -File -Recurse -Filter $Filter | Where-Object { $_.FullName -notmatch '[\\/]\.git([\\/]|$)' })
        foreach ($file in $files) {
            $relative = $file.FullName.Substring($Source.TrimEnd('\', '/').Length + 1)
            $sourceHash = Hash-OrMissing $file.FullName
            $targetHash = Hash-OrMissing (Join-Path $Destination $relative)
            $status = if (-not $targetHash) { 'MISSING' } elseif ($sourceHash -eq $targetHash) { 'MATCH' } else { 'DIFFERS' }
            $checks += [ordered]@{ path = $relative.Replace('\', '/'); status = $status; repo_sha256 = $sourceHash; installed_sha256 = $targetHash }
        }
    }
    return [ordered]@{
        source_count = $checks.Count
        missing_count = @($checks | Where-Object { $_.status -eq 'MISSING' }).Count
        differing_count = @($checks | Where-Object { $_.status -eq 'DIFFERS' }).Count
        files = $checks
    }
}
$head = Read-Git @('rev-parse', '--verify', 'HEAD')
$branch = Read-Git @('symbolic-ref', '--quiet', '--short', 'HEAD')
$upstream = Read-Git @('rev-parse', '--verify', '@{upstream}')
$worktreeClean = -not [bool](Read-Git @('status', '--porcelain'))
$failures = @()
$warnings = @()
$remote = [ordered]@{ status = 'NOT_CHECKED'; sha = $null; ref = $null; local_tracking_sha = $upstream }
if (-not $Offline) {
    $remoteName = Read-Git @('config', '--get', "branch.$branch.remote")
    $remoteRef = Read-Git @('config', '--get', "branch.$branch.merge")
    $remote.ref = $remoteRef
    # Fresh observation, not cached origin/master; do not print remote URL or stderr.
    $lines = @()
    $remoteExit = 1
    try {
        $lines = @(& git -C $Repo ls-remote --exit-code $remoteName $remoteRef 2>$null)
        $remoteExit = $LASTEXITCODE
    } catch {
        # Windows PowerShell 5.1 may promote native stderr to a terminating error.
        # Preserve unavailable status without exposing URLs, credentials or stderr.
        $lines = @()
    }
    if ($remoteExit -ne 0 -or $lines.Count -ne 1 -or $lines[0] -notmatch '^([0-9a-f]{40,64})\s') {
        $remote.status = 'UNAVAILABLE'; $warnings += 'remote_unavailable: renew access or investigate network; no fresh version proof'
    } else {
        $remote.sha = $Matches[1]; $remote.status = 'OBSERVED'
        if ($head -ne $remote.sha) { $failures += 'head_remote_mismatch: push or pull required; inspect divergence first' }
        if ($upstream -ne $remote.sha) { $warnings += 'tracking_ref_stale: origin/upstream cache is not current remote evidence' }
    }
} else { $warnings += 'offline: fresh remote was not checked' }
if (-not $worktreeClean) { $warnings += 'dirty_worktree: changes are not represented by HEAD' }
$agentsSource = Hash-OrMissing (Join-Path $Repo 'global\AGENTS.md')
$agentsInstalled = Hash-OrMissing (Join-Path $CodexHome 'AGENTS.md')
$agents = [ordered]@{ repo_sha256 = $agentsSource; installed_sha256 = $agentsInstalled; status = 'MATCH' }
if (-not $agentsSource -or -not $agentsInstalled -or $agentsSource -ne $agentsInstalled) { $agents.status = 'FAIL'; $failures += 'global_instructions_missing_or_different' }
if (Test-Path -LiteralPath (Join-Path $CodexHome 'AGENTS.override.md')) { $warnings += 'global_override_present: verify effective instruction precedence in the new session' }
$skillCandidates = @((Join-Path $CodexHome 'skills'), (Join-Path $HomePath '.agents\skills'))
$skills = @()
foreach ($candidate in $skillCandidates) {
    if (-not (Test-Path -LiteralPath $candidate -PathType Container)) { continue }
    $item = Get-Item -LiteralPath $candidate
    $tree = Compare-Tree (Join-Path $Repo 'zcode\skills') $candidate 'SKILL.md'
    $skills += [ordered]@{ location = $candidate; link_type = [string]$item.LinkType; source_count = $tree.source_count; missing_count = $tree.missing_count; differing_count = $tree.differing_count }
}
$matchingSkills = @($skills | Where-Object { $_.source_count -gt 0 -and $_.missing_count -eq 0 -and $_.differing_count -eq 0 })
if (-not $matchingSkills.Count) { $failures += 'no_complete_matching_user_skill_installation' }
$memories = Compare-Tree (Join-Path $Repo 'codex\memories') (Join-Path $CodexHome 'memories') '*'
if ($memories.source_count -eq 0 -or $memories.missing_count -gt 0) { $failures += 'memory_source_or_installed_files_missing' }
if ($memories.differing_count -gt 0) { $warnings += 'memory_divergence: may be intentional local-newer edits; reconcile selected files, never overwrite blindly' }
$status = if ($failures.Count) { 'FAIL' } elseif ($warnings.Count) { 'WARN' } else { 'PASS' }
$result = [ordered]@{
    schema = 'agent-sync-acceptance/1'
    captured_at = (Get-Date).ToUniversalTime().ToString('o')
    evidence_type = 'local_read_only_probe'
    overall_status = 'NOT_ACCEPTED'
    version = [ordered]@{ status = $status; head = $head; branch = $branch; worktree_clean = $worktreeClean; remote_observation = $remote; codex_home_source = $codexHomeSource; instructions = $agents; skills = $skills; memories = $memories; failures = $failures; warnings = $warnings }
    session = [ordered]@{ status = 'PENDING'; reason = 'Requires a new Agent session and actual loaded instructions, memory snapshot and skill evidence' }
    tools = [ordered]@{ status = 'PENDING'; reason = 'Requires authorized real read-only tool calls; configuration is not runtime proof' }
    outcome = [ordered]@{ status = 'PENDING'; reason = 'Requires a controlled same-task baseline comparison; no improvement inferred from file counts' }
}
$json = $result | ConvertTo-Json -Depth 12
if ($OutputPath) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputPath) | Out-Null
    [IO.File]::WriteAllText($OutputPath, $json, (New-Object Text.UTF8Encoding($false)))
}
$json