# Deterministic decision engine. No network or filesystem writes.
function Select-AgentRoute([hashtable]$Evidence) {
    if ($Evidence.Checkout -eq 'INVALID') { return @{route='WAIT';reason='INVALID_CHECKOUT'} }
    if (-not $Evidence.IdentityMatch) { return @{route='WAIT';reason='IDENTITY_MISMATCH'} }
    if (-not $Evidence.GitClean) { return @{route='WAIT';reason='GIT_RECOVERY_REQUIRED'} }
    if ($Evidence.Remote -eq 'AMBIGUOUS') { return @{route='WAIT';reason='AMBIGUOUS_ENVIRONMENT'} }
    if ($Evidence.Auth -ne 'READY' -or $Evidence.Remote -eq 'UNKNOWN') { return @{route='WAIT';reason='IDENTITY_OR_REMOTE_UNKNOWN'} }
    if ($Evidence.Bound -and $Evidence.Remote -ne 'FOUND') { return @{route='WAIT';reason='BOUND_REMOTE_MISSING'} }
    if ($Evidence.Bound) {
        if ($Evidence.Checkout -eq 'VALID' -and $Evidence.Healthy) { return @{route='R3';reason='BOUND_DEVICE'} }
        return @{route='RR';reason='INCOMPLETE_DEPLOYMENT'}
    }
    if ($Evidence.Auth -ne 'READY' -or $Evidence.Remote -eq 'UNKNOWN') { return @{route='WAIT';reason='IDENTITY_OR_REMOTE_UNKNOWN'} }
    if ($Evidence.Remote -eq 'FOUND') { return @{route='R2';reason='EXISTING_ENVIRONMENT_UNBOUND_DEVICE'} }
    if ($Evidence.Remote -eq 'ABSENT') { return @{route='R1';reason='CONFIRMED_NO_ENVIRONMENT'} }
    return @{route='WAIT';reason='INSUFFICIENT_EVIDENCE'}
}

function Get-AgentCheckout([string]$Path) {
    $ErrorActionPreference='Continue'
    if (-not (Test-Path -LiteralPath $Path)) { return 'ABSENT' }
    $inside = & git -C $Path rev-parse --is-inside-work-tree 2>&1
    if ($LASTEXITCODE -ne 0 -or $inside -ne 'true') { return 'INVALID' }
    $top = & git -C $Path rev-parse --show-toplevel 2>$null
    if ([IO.Path]::GetFullPath($top).TrimEnd('\','/') -ne [IO.Path]::GetFullPath($Path).TrimEnd('\','/')) { return 'INVALID' }
    return 'VALID'
}

function Get-AgentDeploymentHealth([string]$Repo, [string]$HomePath) {
    foreach ($agent in @('.zcode','.codex','.claude','.cursor','.workbuddy')) {
        $item = Get-Item -LiteralPath (Join-Path $HomePath "$agent/skills") -ErrorAction SilentlyContinue
        if (-not $item -or $item.LinkType -ne 'Junction' -or @($item.Target)[0] -ne (Join-Path $Repo 'zcode\skills')) { return $false }
    }
    foreach ($rel in @('.codex/AGENTS.md','.claude/CLAUDE.md','.gemini/GEMINI.md','.config/opencode/AGENTS.md','.workbuddy/AGENTS.md')) {
        $path=Join-Path $HomePath $rel
        if (-not (Test-Path -LiteralPath $path)) { return $false }
        if ((Get-FileHash -LiteralPath $path).Hash -ne (Get-FileHash -LiteralPath (Join-Path $Repo 'global/AGENTS.md')).Hash) { return $false }
    }
    $launcher=Join-Path $HomePath 'bin/asyn.cmd'
    if (-not(Test-Path -LiteralPath $launcher)) { return $false }
    return ((Get-FileHash -LiteralPath $launcher).Hash -eq (Get-FileHash -LiteralPath (Join-Path $Repo 'bin/asyn.cmd')).Hash)
}

function Save-AgentState([string]$Path, [object]$State) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    $tmp=$Path+'.tmp'
    [IO.File]::WriteAllText($tmp,($State | ConvertTo-Json -Depth 8),(New-Object Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}





