param([Parameter(Mandatory=$true)][string]$WorkRoot, [string]$GitleaksPath = $env:GITLEAKS_BIN)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path $WorkRoot ('sync-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $testRoot | Out-Null
$gate = Join-Path $repo 'scripts\check-staged.ps1'
function Expect-Blocked([scriptblock]$action, [string]$label) {
    $blocked = $false
    try { & $action } catch { $blocked = $true }
    if (-not $blocked) { throw "$label was not blocked" }
    Write-Host "PASS $label"
}
& git -C $testRoot init --quiet
if ($LASTEXITCODE -ne 0) { throw 'fixture git init failed' }
[IO.File]::WriteAllText((Join-Path $testRoot 'safe.md'), 'fixture environment notes')
& git -C $testRoot add safe.md
Expect-Blocked { & $gate -Repo $testRoot -GitleaksPath (Join-Path $testRoot 'absent-gitleaks.exe') } 'missing scanner'
& $gate -Repo $testRoot -GitleaksPath $GitleaksPath
Write-Host 'PASS clean staged content'
New-Item -ItemType Directory -Path (Join-Path $testRoot 'private') | Out-Null
[IO.File]::WriteAllText((Join-Path $testRoot 'private\fixture.md'), 'fixture')
& git -C $testRoot add private/fixture.md
Expect-Blocked { & $gate -Repo $testRoot -GitleaksPath $GitleaksPath } 'private staged path'
& git -C $testRoot rm --cached --quiet private/fixture.md
# Synthetic test token created at runtime, never saved in the test source or displayed.
$fake = ('gh' + 'p_') + [guid]::NewGuid().ToString('N') + 'abcd'
[IO.File]::WriteAllText((Join-Path $testRoot 'fixture.txt'), 'password=' + $fake)
$fake = $null
& git -C $testRoot add fixture.txt
Expect-Blocked { & $gate -Repo $testRoot -GitleaksPath $GitleaksPath } 'secret staged content'
foreach ($name in @('CODEX_PROVIDER_BASE_URL', 'MARKETPLACE_OPENAI_PRIMARY_RUNTIME', 'MARKETPLACE_OPENAI_BUNDLED', 'MARKETPLACE_PM_SKILLS', 'MARKETPLACE_PONYTAIL')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
Expect-Blocked { & (Join-Path $repo 'render-environment.ps1') -OutputDirectory (Join-Path $testRoot 'unresolved') } 'unresolved structural placeholder'
Expect-Blocked { & (Join-Path $repo 'render-environment.ps1') -OutputDirectory (Join-Path $HOME '.codex\fixture-output') } 'active config subtree'
Write-Host 'ALL_SYNC_SAFETY_TESTS_PASS'
