# Safety gate for exactly the current index. No secret contents are printed.
param([string]$Repo = (Split-Path -Parent $PSScriptRoot), [string]$GitleaksPath = $env:GITLEAKS_BIN)
$ErrorActionPreference = 'Stop'
$names = @(& git -c core.quotepath=false -C $Repo diff --cached --name-only --diff-filter=ACMR)
if ($LASTEXITCODE -ne 0) { throw 'Cannot read staged paths' }
$danger = @($names | Where-Object {
    $_ -match '(^|/)(\.git|node_modules|\.venv|venv|__pycache__|private|sessions|archived_sessions)(/|$)' -or
    $_ -match '^projects/workspace-default/(Agent-sync|\.zcode)/' -or
    $_ -match '(^|/)(auth\.json|credentials\.json|provider_config\.json|credentials\.env|\.env)$'
})
if ($danger.Count) { throw 'Unsafe staged paths; inspect git status locally (no contents displayed)' }
$links = @(& git -C $Repo diff --cached --raw | Where-Object { $_ -match '^:\d+ 160000 ' })
if ($links.Count) { throw 'New embedded Git repository in index; refusing commit' }
if (-not $names.Count) { return }
if (-not $GitleaksPath) {
    $found = Get-Command gitleaks -ErrorAction SilentlyContinue
    if ($found) { $GitleaksPath = $found.Source }
}
if (-not $GitleaksPath -or -not (Test-Path -LiteralPath $GitleaksPath)) { throw 'Install gitleaks or set GITLEAKS_BIN (fail closed). Scope: this staged-index gate and its test fixture (tests/test_sync.ps1); the daily sync.ps1 push gate uses lint/secret-patterns.txt and does NOT need gitleaks.' }
$report = & $GitleaksPath git $Repo --pre-commit --staged --redact=100 --no-banner --no-color --log-level error --report-format json --report-path - --max-archive-depth 1 2>$null
$rc = $LASTEXITCODE
if ($rc -ne 0) {
    if ($rc -eq 1 -and $report) {
        $findings = @((($report -join "`n") | ConvertFrom-Json))
        Write-Host "Secret scan blocked: findings=$($findings.Count); values suppressed"
        $findings | Select-Object RuleID, File, StartLine, EndLine | Format-Table -AutoSize
    }
    throw "Secret scan refused commit: exit=$rc; no automatic allowlist"
}
Write-Host "Staged safety gate passed ($($names.Count) files; gitleaks redacted; one archive level)."
