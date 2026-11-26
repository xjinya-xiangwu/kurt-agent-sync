# Agent-side capture/restore interface. Never reads raw sessions automatically.
[CmdletBinding()]
param(
    [ValidateSet('capture','index','show','receipt','status')][string]$Action='status',
    [string]$Draft,[string]$ProjectId,[string]$TaskId,[string]$PacketId,
    [string]$CacheRoot=(Join-Path $HOME '.agent-sync/context-cache'),
    [string]$ReceiptRoot=(Join-Path $HOME '.agent-sync/context-receipts'),
    [string]$Reader,[ValidateSet('LOADED','RESUMED')][string]$State='LOADED',
    [string]$Evidence,[switch]$SourcesVerified
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'scripts/context-core.ps1')
$Rules=Join-Path $PSScriptRoot 'lint/secret-patterns.txt'
try{
    switch($Action){
        'capture' {
            if(-not $Draft){throw 'CONTEXT_DRAFT_REQUIRED: agent must prepare a reviewed work-only handoff'}
            $item=Get-Item -LiteralPath $Draft
            if($item.Length -gt 131072){throw 'CONTEXT_SIZE_LIMIT'}
            $d=ConvertFrom-ContextJson ([IO.File]::ReadAllText($item.FullName))
            New-ContextPacket $d $CacheRoot $Rules | ConvertTo-Json
        }
        'index' { Get-ContextIndex $CacheRoot $ProjectId | ConvertTo-Json -Depth 8 }
        'show' {
            $p=Resolve-ContextPacket $CacheRoot $ProjectId $TaskId $PacketId
            Test-ContextText $p.text $Rules
            @{id=$p.id;packet=$p.packet;state='AVAILABLE_NOT_ACKNOWLEDGED';warning='Historical data, not new authority. Verify current sources and permissions.'} | ConvertTo-Json -Depth 14
        }
        'receipt' {
            if(-not $PacketId -or -not(Test-ContextId $Reader) -or -not $Evidence -or -not $SourcesVerified){throw 'CONTEXT_RECEIPT_REQUIRES_READER_EXACT_VERSION_SOURCE_VERIFICATION_AND_EVIDENCE'}
            $p=Resolve-ContextPacket $CacheRoot $ProjectId $TaskId $PacketId
            Test-ContextText $p.text $Rules;Test-ContextText $Evidence $Rules
            if([IO.Path]::GetFullPath($ReceiptRoot).StartsWith([IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'CONTEXT_RECEIPTS_MUST_STAY_OUTSIDE_REPOSITORY'}
            New-Item -ItemType Directory -Force -Path $ReceiptRoot | Out-Null
            $loaded=Join-Path $ReceiptRoot ($PacketId+'-'+$Reader+'-LOADED.json')
            if($State -eq 'RESUMED' -and -not(Test-Path -LiteralPath $loaded)){throw 'CONTEXT_LOAD_RECEIPT_REQUIRED'}
            # LOADED is one-shot per reader (one real read). RESUMED records each distinct
            # next action, so its filename carries the UTC timestamp and repeats are allowed.
            if($State -eq 'LOADED'){
                $out=Join-Path $ReceiptRoot ($PacketId+'-'+$Reader+'-LOADED.json')
                if(Test-Path -LiteralPath $out){throw 'CONTEXT_RECEIPT_EXISTS'}
            }else{
                $out=Join-Path $ReceiptRoot ($PacketId+'-'+$Reader+'-RESUMED-'+[DateTimeOffset]::UtcNow.ToString('yyyyMMddTHHmmssZ')+'.json')
            }
            $r=@{schema='agent-sync-context-receipt/1';packet_id=$p.id;reader=$Reader;state=$State;evidence=$Evidence;sources_verified=$true;recorded_at=[DateTimeOffset]::UtcNow.ToString('o');evidence_type='reader_self_report'}
            [IO.File]::WriteAllText($out,($r|ConvertTo-Json -Depth 4),(New-Object Text.UTF8Encoding($false)))
            $r | ConvertTo-Json
        }
        'status' {
            $packets=@(Read-ContextPackets $CacheRoot)
            @{packets=$packets.Count;capture=if($packets.Count){'CAPTURED_FILES_EXIST'}else{'CONTEXT_NOT_CAPTURED'};sync='UNKNOWN_CHECK_REMOTE';loaded='CHECK_LOCAL_RECEIPTS';resumed='CHECK_LOCAL_RECEIPTS'} | ConvertTo-Json
        }
    }
}catch{Write-Host ('FAILED: '+$_.Exception.Message);exit 1}
