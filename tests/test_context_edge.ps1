# Supplementary edge tests for task context handoff v1 (beyond test_context.ps1).
# Isolated WorkRoot; reuses scripts/context-core.ps1 directly.
param([Parameter(Mandatory=$true)][string]$WorkRoot)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/context-core.ps1')
$root=Join-Path $WorkRoot ('ctx-edge-'+[guid]::NewGuid().ToString('N'))
$cache=Join-Path $root 'cache'
$repo=Join-Path $root 'repo'
$rules=Join-Path (Split-Path -Parent $PSScriptRoot) 'lint/secret-patterns.txt'
$n=0
function Check($value,$expected,$label){if($value -ne $expected){throw "FAIL $label (got: $value)"};$script:n++;Write-Host "PASS $label"}
function Block([scriptblock]$fn,$label){$yes=$false;try{& $fn | Out-Null}catch{$yes=$true};Check $yes $true $label}
function Draft { @{schema='agent-sync-context/1';project_id='edge-proj';task_id='edge-task';goal='Edge coverage';latest_request='Add edge tests';scope=@('edge only');constraints=@('No credentials');decisions=@('Reuse core');assumptions=@('n/a');completed=@(@{item='Setup';evidence='fixture'});sources=@(@{kind='git';ref='commit:fixture'});local_only=@();blockers=@();failed_attempts=@();next_steps=@('Run assertions');dependencies=@('PowerShell 5.1');author='edge-agent';data_class='work';reviewed=$true;parents=@();expires_at='2099-01-01T00:00:00Z'} }

# TC-CTX-EDGE-001: draft over 128 KiB rejected at capture
$big=Draft;$big.goal=('x'*200000)
Block {New-ContextPacket $big $cache $rules} 'oversized draft rejected CONTEXT_SIZE_LIMIT'

# TC-CTX-EDGE-002: status action with zero packets reports CONTEXT_NOT_CAPTURED
$cli=Join-Path (Split-Path -Parent $PSScriptRoot) 'context.ps1'
$st=& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action status -CacheRoot $cache
Check (($st | Out-String) -match 'CONTEXT_NOT_CAPTURED') $true 'status reports not-captured on empty cache'

# TC-CTX-EDGE-003: baseline capture succeeds
$d=Draft
$p=New-ContextPacket $d $cache $rules
Check (Test-Path -LiteralPath $p.path) $true 'baseline capture writes packet'

# TC-CTX-EDGE-004: captured_at is engine-injected => identical draft recaptures as a NEW immutable version (documented semantics)
$dup=New-ContextPacket (Draft) $cache $rules
Check ($dup.id -ne $p.id) $true 'identical draft recaptures as new version (captured_at injected)'
Block {Resolve-ContextPacket $cache 'edge-proj' 'edge-task'} 'recapture without parent link creates concurrent heads'

# TC-CTX-EDGE-005: status after capture reports captured files
$st2=& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action status -CacheRoot $cache
Check (($st2 | Out-String) -match 'CAPTURED_FILES_EXIST') $true 'status reports captured after capture'

# TC-CTX-EDGE-006: deploy twice is idempotent (second run copies nothing, no error)
Sync-ContextPackets $repo $cache collect $rules
Sync-ContextPackets $repo (Join-Path $root 't1') deploy $rules
Sync-ContextPackets $repo (Join-Path $root 't1') deploy $rules
Check @(Get-ChildItem (Join-Path (Join-Path $root 't1') 'edge-proj/edge-task') -File).Count 2 'idempotent deploy keeps both immutable versions, no dupes'

# TC-CTX-EDGE-007: corrupt packet already in destination blocks deploy of unrelated new packet (fail closed)
$tamperRoot=Join-Path $root 't2'
Sync-ContextPackets $repo $tamperRoot deploy $rules
[IO.File]::AppendAllText((Get-ChildItem (Join-Path $tamperRoot 'edge-proj/edge-task') -File | Select-Object -First 1).FullName,'x')
$d2=Draft;$d2.task_id='second-task'
New-ContextPacket $d2 $cache $rules | Out-Null
Sync-ContextPackets $repo $cache collect $rules
Block {Sync-ContextPackets $repo $tamperRoot deploy $rules} 'corrupt destination blocks whole deploy'

# TC-CTX-EDGE-008: LOADED one-shot; RESUMED repeatable for distinct next actions (timestamped files)
$receipts=Join-Path $root 'receipts'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $cache -ReceiptRoot $receipts -ProjectId edge-proj -TaskId edge-task -PacketId $p.id -Reader edge-reader -State LOADED -Evidence 'first load verified' -SourcesVerified | Out-Null
Check $LASTEXITCODE 0 'first LOADED receipt accepted'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $cache -ReceiptRoot $receipts -ProjectId edge-proj -TaskId edge-task -PacketId $p.id -Reader edge-reader -State LOADED -Evidence 'second load attempt' -SourcesVerified | Out-Null
Check ($LASTEXITCODE -ne 0) $true 'duplicate LOADED rejected CONTEXT_RECEIPT_EXISTS'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $cache -ReceiptRoot $receipts -ProjectId edge-proj -TaskId edge-task -PacketId $p.id -Reader edge-reader -State RESUMED -Evidence 'first next action result committed abc123' -SourcesVerified | Out-Null
Check $LASTEXITCODE 0 'first RESUMED after LOADED accepted'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $cache -ReceiptRoot $receipts -ProjectId edge-proj -TaskId edge-task -PacketId $p.id -Reader edge-reader -State RESUMED -Evidence 'second distinct next action result pushed def456' -SourcesVerified | Out-Null
Check $LASTEXITCODE 0 'second RESUMED (distinct action) allowed'
Check @(Get-ChildItem $receipts -File -Filter '*-LOADED.json').Count 1 'LOADED stays single file'
Check @(Get-ChildItem $receipts -File -Filter '*-RESUMED-*.json').Count 2 'each RESUMED lands in its own timestamped file'

# TC-CTX-EDGE-009: non-head explicit version still resolvable after descendant exists
$d3=Draft;$d3.parents=@($p.id)
$p3=New-ContextPacket $d3 $cache $rules
Check (Resolve-ContextPacket $cache 'edge-proj' 'edge-task' $p.id).id $p.id 'parent version resolvable by explicit id'

# TC-CTX-EDGE-010: show with explicit non-head version succeeds and warns
$out=& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action show -CacheRoot $cache -ProjectId edge-proj -TaskId edge-task -PacketId $p.id
Check (($out | Out-String) -match 'AVAILABLE_NOT_ACKNOWLEDGED') $true 'show of parent version returns explicit warning state'

# TC-CTX-EDGE-011: unknown PacketId blocked
Block {Resolve-ContextPacket $cache 'edge-proj' 'edge-task' ('a'*64)} 'unknown packet id rejected'

# TC-CTX-EDGE-012: bad reader name blocked
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $cache -ReceiptRoot (Join-Path $root 'r2') -ProjectId edge-proj -TaskId edge-task -PacketId $p.id -Reader 'Bad../Reader' -State LOADED -Evidence 'x' -SourcesVerified | Out-Null
Check ($LASTEXITCODE -ne 0) $true 'invalid reader identity blocked'

# TC-CTX-EDGE-013: evidence containing a secret pattern blocked
$sec=Draft;$sec.task_id='sec-task';$sp=New-ContextPacket $sec $cache $rules
& powershell -NoProfile -ExecutionPolicy Bypass -File $cli -Action receipt -CacheRoot $cache -ReceiptRoot (Join-Path $root 'r3') -ProjectId edge-proj -TaskId sec-task -PacketId $sp.id -Reader edge-reader -State LOADED -Evidence ('ghp_'+[guid]::NewGuid().ToString('N')+'abcd') -SourcesVerified | Out-Null
Check ($LASTEXITCODE -ne 0) $true 'secret in evidence blocked'

Write-Host "ALL_EDGE_TESTS_PASS assertions=$n"
