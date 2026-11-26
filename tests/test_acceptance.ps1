# PS 5.1-compatible fixture tests; no real HOME, network, credentials, or services.
param([Parameter(Mandatory=$true)][string]$WorkRoot)
$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\verify-acceptance.ps1'
if (-not (Test-Path -LiteralPath $scriptPath)) { throw 'RED: verify-acceptance.ps1 is not implemented' }
$root = Join-Path $WorkRoot ('acceptance-test-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $root 'repo'
$fakeHome = Join-Path $root 'home'
$fakeCodex = Join-Path $fakeHome 'custom-codex-home'
$remote = Join-Path $root 'remote.git'
$utf8 = New-Object Text.UTF8Encoding($false)
function Write-Fixture([string]$Path, [string]$Text) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Git-Fixture([string[]]$GitArgs) {
    & git @GitArgs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw ('Fixture git failed: ' + ($GitArgs -join ' ')) }
}
function Assert-Fixture([bool]$Condition, [string]$Label) {
    if (-not $Condition) { throw "FAIL $Label" }
    Write-Host "PASS $Label"
}
function Snapshot([switch]$Offline) {
    $args0 = @{ Repo = $repo; HomePath = $fakeHome; CodexHome = $fakeCodex }
    if ($Offline) { $args0.Offline = $true }
    $json = & $scriptPath @args0
    return ($json -join "`n" | ConvertFrom-Json)
}
Write-Fixture (Join-Path $repo 'global\AGENTS.md') 'fixture instructions'
Write-Fixture (Join-Path $repo 'zcode\skills\fixture\SKILL.md') "---`nname: fixture`ndescription: acceptance fixture`n---`nfixture body"
Write-Fixture (Join-Path $repo 'codex\memories\MEMORY.md') 'fixture index'
Write-Fixture (Join-Path $repo 'codex\memories\memory_summary.md') 'fixture summary'
Write-Fixture (Join-Path $repo 'codex\memories\rollout_summaries\fixture.md') 'fixture historic summary'
Write-Fixture (Join-Path $fakeCodex 'AGENTS.md') 'fixture instructions'
Write-Fixture (Join-Path $fakeCodex 'memories\MEMORY.md') 'fixture index'
Write-Fixture (Join-Path $fakeCodex 'memories\memory_summary.md') 'fixture summary'
Write-Fixture (Join-Path $fakeCodex 'memories\rollout_summaries\fixture.md') 'fixture historic summary'
New-Item -ItemType Directory -Force -Path (Join-Path $fakeCodex 'skills') | Out-Null
Copy-Item -LiteralPath (Join-Path $repo 'zcode\skills\fixture') -Destination (Join-Path $fakeCodex 'skills') -Recurse
Git-Fixture @('init', '--quiet', '--bare', $remote)
Git-Fixture @('init', '--quiet', $repo)
Git-Fixture @('-C', $repo, 'config', 'user.name', 'Acceptance Fixture')
Git-Fixture @('-C', $repo, 'config', 'user.email', 'fixture@example.invalid')
Git-Fixture @('-C', $repo, 'add', '.')
Git-Fixture @('-C', $repo, 'commit', '--quiet', '-m', 'fixture')
Git-Fixture @('-C', $repo, 'remote', 'add', 'origin', $remote)
Git-Fixture @('-C', $repo, 'push', '--quiet', '-u', 'origin', 'HEAD')
$before = (Get-FileHash (Join-Path $fakeCodex 'memories\MEMORY.md')).Hash
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'PASS') 'fresh remote and installed assets pass version gate'
Assert-Fixture ($r.overall_status -eq 'NOT_ACCEPTED' -and $r.session.status -eq 'PENDING' -and $r.tools.status -eq 'PENDING' -and $r.outcome.status -eq 'PENDING') 'version pass never implies runtime or effectiveness acceptance'
Assert-Fixture ($r.version.codex_home_source -eq 'parameter' -and $r.version.memories.missing_count -eq 0) 'explicit custom CODEX_HOME honored'
$r = Snapshot -Offline
Assert-Fixture ($r.version.status -eq 'WARN' -and $r.version.remote_observation.status -eq 'NOT_CHECKED') 'offline mode never reports fresh remote verification'
Write-Fixture (Join-Path $fakeCodex 'memories\MEMORY.md') 'locally newer index'
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'WARN' -and $r.version.memories.differing_count -eq 1) 'local-newer memory divergence is reported without overwrite'
Assert-Fixture ((Get-FileHash (Join-Path $fakeCodex 'memories\MEMORY.md')).Hash -ne $before) 'inspection leaves local memory intact'
Write-Fixture (Join-Path $fakeCodex 'memories\MEMORY.md') 'fixture index'
Write-Fixture (Join-Path $fakeCodex 'skills\fixture\SKILL.md') 'wrong skill'
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'FAIL') 'wrong deployed skill content fails version gate'
Copy-Item -LiteralPath (Join-Path $repo 'zcode\skills\fixture\SKILL.md') -Destination (Join-Path $fakeCodex 'skills\fixture\SKILL.md') -Force
Write-Fixture (Join-Path $repo 'uncommitted.md') 'fixture dirty change'
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'WARN' -and -not $r.version.worktree_clean) 'uncommitted changes invalidate a clean reproducible baseline'
Git-Fixture @('-C', $repo, 'add', '.')
Git-Fixture @('-C', $repo, 'commit', '--quiet', '-m', 'ahead fixture')
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'FAIL') 'unpushed HEAD cannot pass remote equality'
Assert-Fixture ($r.evidence_type -eq 'local_read_only_probe') 'fixture execution is labeled local evidence only'
Git-Fixture @('-C', $repo, 'push', '--quiet', 'origin', 'HEAD')
Write-Fixture (Join-Path $fakeCodex 'AGENTS.md') 'wrong instructions'
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'FAIL' -and $r.version.instructions.status -eq 'FAIL') 'different global instructions fail asset gate'
Write-Fixture (Join-Path $fakeCodex 'AGENTS.md') 'fixture instructions'
$blocked = $false
try { & $scriptPath -Repo $repo -HomePath $fakeHome -CodexHome $fakeCodex -OutputPath (Join-Path $fakeCodex 'probe.json') | Out-Null } catch { $blocked = $true }
Assert-Fixture ($blocked -and -not (Test-Path (Join-Path $fakeCodex 'probe.json'))) 'active Agent directory cannot receive evidence output'
$output = Join-Path $root 'probe.json'
& $scriptPath -Repo $repo -HomePath $fakeHome -CodexHome $fakeCodex -OutputPath $output | Out-Null
$blocked = $false
try { & $scriptPath -Repo $repo -HomePath $fakeHome -CodexHome $fakeCodex -OutputPath $output | Out-Null } catch { $blocked = $true }
Assert-Fixture ($blocked) 'existing evidence cannot be overwritten'
# Simulated deployed-file absence is a fixture, never a real user memory deletion.
$sampleMemory = Join-Path $fakeCodex 'memories\rollout_summaries\fixture.md'
Move-Item -LiteralPath $sampleMemory -Destination ($sampleMemory + '.moved')
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'FAIL' -and $r.version.memories.missing_count -eq 1) 'missing deployed memory fails asset gate'
Move-Item -LiteralPath ($sampleMemory + '.moved') -Destination $sampleMemory
Git-Fixture @('-C', $repo, 'remote', 'set-url', 'origin', (Join-Path $root 'absent-remote.git'))
$r = Snapshot
Assert-Fixture ($r.version.status -eq 'WARN' -and $r.version.remote_observation.status -eq 'UNAVAILABLE') 'remote failure is unavailable evidence, never false PASS'
Write-Host 'ALL_ACCEPTANCE_TESTS_PASS (15 assertions; temporary fixtures retained under WorkRoot)'