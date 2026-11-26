param([string]$WorkRoot)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/router-core.ps1')
$n=0
function Check($actual,$expected,$label){if($actual -ne $expected){throw "$label expected=$expected actual=$actual"};$script:n++;Write-Host "PASS $label"}
function Evidence { @{ Checkout='ABSENT'; Bound=$false; Healthy=$false; Remote='UNKNOWN'; Auth='UNKNOWN'; IdentityMatch=$true; GitClean=$true } }
$e=Evidence; Check (Select-AgentRoute $e).route 'WAIT' 'unknown is not a new user'
$e=Evidence;$e.Remote='ABSENT';$e.Auth='READY';Check (Select-AgentRoute $e).route 'R1' 'confirmed new user'
$e=Evidence;$e.Remote='FOUND';$e.Auth='READY';Check (Select-AgentRoute $e).route 'R2' 'existing user new device'
$e.Checkout='VALID';Check (Select-AgentRoute $e).route 'R2' 'downloaded seed is not a binding'
$e.Bound=$true;$e.Healthy=$true;Check (Select-AgentRoute $e).route 'R3' 'bound healthy device'
$e.Healthy=$false;Check (Select-AgentRoute $e).route 'RR' 'partial deployment resumes'
$e.IdentityMatch=$false;Check (Select-AgentRoute $e).route 'WAIT' 'identity mismatch blocks writes'
$e=Evidence;$e.Checkout='INVALID';Check (Select-AgentRoute $e).route 'WAIT' 'corrupt checkout is not R3'
$e=Evidence;$e.Remote='FOUND';$e.GitClean=$false;Check (Select-AgentRoute $e).route 'WAIT' 'dirty checkout preserved'
$e=Evidence;$e.Auth='READY';$e.Remote='AMBIGUOUS';Check (Select-AgentRoute $e).route 'WAIT' 'multiple environments never first match'
$e=Evidence;$e.Remote='UNKNOWN';$e.Auth='READY';$e.Bound=$true;$e.Healthy=$true;Check (Select-AgentRoute $e).route 'WAIT' 'remote query failure never creates repo'
. (Join-Path $PSScriptRoot '../scripts/asset-merge.ps1')
Check (Get-AssetDecision 'a' 'a' 'b') 'DOWNLOAD' 'remote edit propagates by hash'
Check (Get-AssetDecision 'a' 'b' 'a') 'UPLOAD' 'local edit propagates by hash'
Check (Get-AssetDecision 'a' 'b' 'c') 'CONFLICT' 'concurrent edits preserve both'
Check (Get-AssetDecision 'a' $null 'a') 'CONFLICT' 'deletion is not implicit'
Check (Get-AssetDecision $null 'a' 'b') 'CONFLICT' 'first adoption conflict is not time based'
if(-not $WorkRoot){$WorkRoot=Join-Path $env:TEMP 'agent-sync-tests'}
$fixture=Join-Path $WorkRoot ([guid]::NewGuid().ToString('N'))
$repo=Join-Path $fixture 'repo';$home2=Join-Path $fixture 'home'
New-Item -ItemType Directory -Force -Path (Join-Path $repo 'codex/memories'),(Join-Path $home2 '.codex/memories') | Out-Null
[IO.File]::WriteAllText((Join-Path $repo 'codex/memories/example.md'),'first')
Merge-AgentAssets $repo $home2 deploy
Check ([IO.File]::ReadAllText((Join-Path $home2 '.codex/memories/example.md'))) 'first' 'actual initial download'
[IO.File]::WriteAllText((Join-Path $repo 'codex/memories/example.md'),'remote-edit')
Merge-AgentAssets $repo $home2 deploy
Check ([IO.File]::ReadAllText((Join-Path $home2 '.codex/memories/example.md'))) 'remote-edit' 'actual remote update'
[IO.File]::WriteAllText((Join-Path $home2 '.codex/memories/example.md'),'local-edit')
Merge-AgentAssets $repo $home2 collect
Check ([IO.File]::ReadAllText((Join-Path $repo 'codex/memories/example.md'))) 'local-edit' 'actual upload'
Merge-AgentAssets $repo $home2 deploy
[IO.File]::WriteAllText((Join-Path $home2 '.codex/memories/example.md'),'left')
[IO.File]::WriteAllText((Join-Path $repo 'codex/memories/example.md'),'right')
$blocked=$false;try{Merge-AgentAssets $repo $home2 collect}catch{$blocked=$true}
Check $blocked $true 'actual conflict blocks all writes'
Check ([IO.File]::ReadAllText((Join-Path $home2 '.codex/memories/example.md'))) 'left' 'local conflict content intact'
Check ([IO.File]::ReadAllText((Join-Path $repo 'codex/memories/example.md'))) 'right' 'remote conflict content intact'
. (Join-Path $PSScriptRoot '../scripts/new-environment.ps1')
$isolated=Join-Path $fixture 'new-user'
New-AgentEnvironment (Split-Path -Parent $PSScriptRoot) $isolated
Check (Test-Path -LiteralPath (Join-Path $isolated 'codex/memories/MEMORY.md')) $false 'new user excludes personal memory'
Check ([IO.File]::ReadAllText((Join-Path $isolated 'AGENTS.md')).Contains('Kurt')) $false 'new user excludes personal global instructions'
Check (Test-Path -LiteralPath (Join-Path $isolated '.git')) $false 'new user excludes seed git history'
Check (Test-Path -LiteralPath (Join-Path $isolated 'scripts/asset-merge.ps1')) $true 'new user has runtime merger'
$invalid=Join-Path $fixture 'invalid';New-Item -ItemType Directory -Force -Path (Join-Path $invalid '.git') | Out-Null
Check (Get-AgentCheckout $invalid) 'INVALID' 'real empty dotgit rejected'
Write-Host "ALL_ROUTER_TESTS_PASS assertions=$n"


