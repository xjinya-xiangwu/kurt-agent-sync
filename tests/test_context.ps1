param([Parameter(Mandatory=$true)][string]$WorkRoot)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/context-core.ps1')
$root=Join-Path $WorkRoot ('context-'+[guid]::NewGuid().ToString('N'))
$repo=Join-Path $root 'repo';$cache=Join-Path $root 'cache'
$n=0
function Check($value,$expected,$label){if($value -ne $expected){throw "FAIL $label"};$script:n++;Write-Host "PASS $label"}
function Block([scriptblock]$fn,$label){$yes=$false;try{& $fn | Out-Null}catch{$yes=$true};Check $yes $true $label}
function Draft { @{schema='agent-sync-context/1';project_id='agent-sync';task_id='context-sync';goal='Implement portable handoff';latest_request='Ship and broadcast';scope=@('context only');constraints=@('No credentials');decisions=@('Use immutable packets');assumptions=@('Clean-device validation pending');completed=@(@{item='Tests';evidence='local fixture'});sources=@(@{kind='git';ref='commit:fixture'});local_only=@();blockers=@();failed_attempts=@();next_steps=@('Verify latest source');dependencies=@('PowerShell 5.1');author='fixture-agent';data_class='work';reviewed=$true;parents=@();expires_at='2099-01-01T00:00:00Z'} }
$d=Draft
$p=New-ContextPacket $d $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')
Check (Test-Path -LiteralPath $p.path) $true 'capture writes immutable packet'
$index=Get-ContextIndex $cache 'agent-sync'
Check $index.tasks.Count 1 'index locates project task'
Check (Resolve-ContextPacket $cache 'agent-sync' 'context-sync').id $p.id 'unique task resolves'
Sync-ContextPackets $repo $cache collect (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')
$target=Join-Path $root 'target'
Sync-ContextPackets $repo $target deploy (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')
Check (Resolve-ContextPacket $target 'agent-sync' 'context-sync').id $p.id 'target device retrieves same version'
& git -C $repo init --quiet
if($LASTEXITCODE -ne 0){throw 'fixture init failed'}
Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) '.gitattributes') -Destination (Join-Path $repo '.gitattributes')
& git -C $repo -c core.autocrlf=true add .
& git -C $repo -c user.name=fixture -c user.email=fixture@example.invalid commit --quiet -m fixture
if($LASTEXITCODE -ne 0){throw 'fixture commit failed'}
$clone=Join-Path $root 'clone'
& git -c core.autocrlf=true clone --quiet $repo $clone
if($LASTEXITCODE -ne 0){throw 'fixture clone failed'}
Check (Resolve-ContextPacket (Join-Path $clone 'contexts') 'agent-sync' 'context-sync').id $p.id 'Git CRLF checkout preserves packet hash'
$d2=Draft;$d2.parents=@($p.id);$d2.goal='Updated handoff';$p2=New-ContextPacket $d2 $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')
Check (Resolve-ContextPacket $cache 'agent-sync' 'context-sync').id $p2.id 'descendant supersedes predecessor'
$d3=Draft;$d3.parents=@($p.id);$d3.goal='Concurrent work';$p3=New-ContextPacket $d3 $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')
Block {Resolve-ContextPacket $cache 'agent-sync' 'context-sync'} 'concurrent heads require disambiguation'
Check (Resolve-ContextPacket $cache 'agent-sync' 'context-sync' $p2.id).id $p2.id 'explicit version can resolve'
$d4=Draft;$d4.task_id='another-task';New-ContextPacket $d4 $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')|Out-Null
Block {Resolve-ContextPacket $cache 'agent-sync' ''} 'multiple tasks never pick newest'
$bad=Draft;$bad.reviewed=$false;Block {New-ContextPacket $bad $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'unreviewed draft blocked'
$bad=Draft;$bad.data_class='private';Block {New-ContextPacket $bad $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'private packet blocked'
$bad=Draft;$bad.project_id='../escape';Block {New-ContextPacket $bad $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'path traversal blocked'
$bad=Draft;$bad.goal=('gh'+'p_')+[guid]::NewGuid().ToString('N')+'abcd';Block {New-ContextPacket $bad $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'synthetic secret blocked without echo'
$empty=Join-Path $root 'empty-rules';[IO.File]::WriteAllText($empty,'# only comments');$bad=Draft;Block {New-ContextPacket $bad $cache $empty} 'empty scanner fails closed'
$bad=Draft;Block {New-ContextPacket $bad $cache (Join-Path $root 'missing-rules')} 'missing scanner fails closed'
$old=Draft;$old.task_id='expired';$old.expires_at='2020-01-01T00:00:00Z';New-ContextPacket $old $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')|Out-Null
Block {Resolve-ContextPacket $cache 'agent-sync' 'expired'} 'expired context never silently resumed'
$bad=Draft;$bad.parents=@(('a'*64));Block {New-ContextPacket $bad $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'orphan parent blocked'
$bad=Draft;$bad.raw_sessions=@('unapproved');Block {New-ContextPacket $bad $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'unexpected raw-session fields blocked'
$bad=Draft;$bad.sources=@(@{kind='git';ref='fixture';extra='hidden'});Block {New-ContextPacket $bad $cache (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'nested unapproved fields blocked'
$cli=Join-Path (Split-Path -Parent $PSScriptRoot) 'context.ps1'
$receipts=Join-Path $root 'receipts'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action show -CacheRoot $target -ProjectId agent-sync -TaskId context-sync | Out-Null
Check $LASTEXITCODE 0 'CLI show resolves target packet'
Check (Test-Path -LiteralPath $receipts) $false 'show never creates loading receipt'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $target -ReceiptRoot $receipts -ProjectId agent-sync -TaskId context-sync -PacketId $p.id -Reader fixture-reader -State RESUMED -Evidence 'fixture action' -SourcesVerified | Out-Null
Check ($LASTEXITCODE -ne 0) $true 'resume requires prior load'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $target -ReceiptRoot $receipts -ProjectId agent-sync -TaskId context-sync -PacketId $p.id -Reader fixture-reader -State LOADED -Evidence 'fixture sources checked' -SourcesVerified | Out-Null
Check $LASTEXITCODE 0 'reader records explicit verified load'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $target -ReceiptRoot $receipts -ProjectId agent-sync -TaskId context-sync -PacketId $p.id -Reader fixture-reader -State RESUMED -Evidence 'fixture next action passed' -SourcesVerified | Out-Null
Check $LASTEXITCODE 0 'reader records explicit resumed result'
Check @(Get-ChildItem $receipts -File).Count 2 'receipts local and separate from packet cache'
[IO.File]::AppendAllText($p.path,'tampered')
Block {Sync-ContextPackets $repo $cache collect (Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt')} 'tampered packet rejected'
Write-Host "ALL_CONTEXT_TESTS_PASS assertions=$n"
