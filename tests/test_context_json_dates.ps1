param([Parameter(Mandatory=$true)][string]$WorkRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'scripts/context-core.ps1')
$root=Join-Path $WorkRoot ('json-date-'+[guid]::NewGuid().ToString('N'))
$cache=Join-Path $root 'cache'
$draft=Get-Content -LiteralPath (Join-Path $repo 'templates/context-packet.json') -Raw
$d=ConvertFrom-ContextJson $draft
if($d.expires_at -isnot [string]){throw 'date string was coerced'}
$d.expires_at='2099-01-01T00:00:00Z'
$d.reviewed=$true
$d.project_id='date-test';$d.task_id='roundtrip'
$p=New-ContextPacket $d $cache (Join-Path $repo 'lint/secret-patterns.txt')
$before=(Get-FileHash -LiteralPath $p.path).Hash
$read=@(Read-ContextPackets $cache)
if($read.Count -ne 1 -or $read[0].packet.expires_at -isnot [string]){throw 'packet read failed'}
if((Get-FileHash -LiteralPath $p.path).Hash -ne $before){throw 'immutable bytes changed'}
$bad=ConvertFrom-ContextJson $draft;$bad.expires_at=123
$blocked=$false;try{Assert-ContextPacket $bad}catch{$blocked=$true}
if(-not $blocked){throw 'non-string date accepted'}
# Capture also parses a JSON draft through the CLI: exercise the current engine.
$d.task_id='cli';$draftPath=Join-Path $root 'draft.json'
[IO.File]::WriteAllText($draftPath,($d|ConvertTo-Json -Depth 12),(New-Object Text.UTF8Encoding($false)))
$engine=(Get-Process -Id $PID).Path
& $engine -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'context.ps1') -Action capture -Draft $draftPath -CacheRoot $cache | Out-Null
if($LASTEXITCODE -ne 0){throw 'CLI capture failed'}
if(@(Read-ContextPackets $cache).Count -ne 2){throw 'CLI packet missing'}
Write-Output ('PASS date-string parsing, packet integrity, invalid-type rejection, CLI capture; PS='+$PSVersionTable.PSVersion)