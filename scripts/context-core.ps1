# Immutable, reviewed work-context packets. Local receipt state is not a synced artifact.
# PowerShell 7.5+ coerces ISO JSON dates by default; keep schema string types.
# Detect the parameter so Windows PowerShell 5.1 remains supported.
function ConvertFrom-ContextJson([string]$Text) {
    $options=@{}
    if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
        $options.DateKind='String'
    }
    return ($Text | ConvertFrom-Json @options)
}
function Test-ContextId([string]$Value) { return ($Value -cmatch '^[a-z0-9][a-z0-9_-]{0,79}$') }
function Test-ContextText([string]$Text,[string]$Rules) {
    if(-not(Test-Path -LiteralPath $Rules)){throw 'CONTEXT_SCANNER_MISSING'}
    $ruleCount=0
    foreach($line in [IO.File]::ReadAllLines($Rules)){
        if($line -match '^\s*#' -or -not $line.Trim()){continue}
        $p=$line -split "`t",3
        if($p.Count -ne 3){throw 'CONTEXT_SCANNER_INVALID'}
        $ruleCount++
        $rx=if($p[1] -eq 'i'){'(?i:'+$p[2]+')'}else{$p[2]}
        if([regex]::IsMatch($Text,$rx)){throw ('CONTEXT_SECRET_BLOCKED rule='+$p[0]+'; content suppressed')}
    }
    if(-not $ruleCount){throw 'CONTEXT_SCANNER_EMPTY'}
}
function Assert-ContextPacket($Packet) {
    foreach($key in @('schema','project_id','task_id','goal','latest_request','scope','constraints','decisions','assumptions','completed','sources','local_only','blockers','failed_attempts','next_steps','dependencies','author','data_class','reviewed','parents','expires_at')){
        if($null -eq $Packet.$key){throw "CONTEXT_FIELD_REQUIRED: $key"}
    }
    $allowed=@('schema','project_id','task_id','goal','latest_request','scope','constraints','decisions','assumptions','completed','sources','local_only','blockers','failed_attempts','next_steps','dependencies','author','data_class','reviewed','parents','expires_at','captured_at')
    $keys=if($Packet -is [System.Collections.IDictionary]){@($Packet.Keys)}else{@($Packet.PSObject.Properties.Name)}
    foreach($key in $keys){if($allowed -notcontains $key){throw 'CONTEXT_UNSUPPORTED_FIELD'}}
    foreach($key in @('scope','constraints','decisions','assumptions','local_only','blockers','failed_attempts','next_steps','dependencies','parents')){
        if($Packet.$key -isnot [array]){throw "CONTEXT_ARRAY_REQUIRED: $key"}
        foreach($value in $Packet.$key){if($value -isnot [string]){throw 'CONTEXT_TEXT_REQUIRED'}}
    }
    foreach($key in @('completed','sources')){
        if($Packet.$key -isnot [array]){throw "CONTEXT_ARRAY_REQUIRED: $key"}
        foreach($value in $Packet.$key){
            $fields=if($value -is [System.Collections.IDictionary]){@($value.Keys)}else{@($value.PSObject.Properties.Name)}
            $expected=if($key -eq 'completed'){@('item','evidence')}else{@('kind','ref')}
            if($fields.Count -ne 2){throw 'CONTEXT_REFERENCE_INVALID'}
            foreach($field in $fields){if($expected -notcontains $field -or $value.$field -isnot [string]){throw 'CONTEXT_REFERENCE_INVALID'}}
        }
    }
    foreach($key in @('goal','latest_request','author','expires_at')){if($Packet.$key -isnot [string]){throw 'CONTEXT_TEXT_REQUIRED'}}
    if($Packet.schema -ne 'agent-sync-context/1' -or $Packet.data_class -ne 'work' -or $Packet.reviewed -ne $true){throw 'CONTEXT_SCOPE_OR_REVIEW_INVALID'}
    if(-not(Test-ContextId $Packet.project_id) -or -not(Test-ContextId $Packet.task_id)){throw 'CONTEXT_ID_INVALID'}
    if(-not $Packet.goal -or -not $Packet.latest_request -or @($Packet.next_steps).Count -eq 0){throw 'CONTEXT_TASK_INCOMPLETE'}
    foreach($id in @($Packet.parents)){if($id -cnotmatch '^[a-f0-9]{64}$'){throw 'CONTEXT_PARENT_INVALID'}}
    [DateTimeOffset]::Parse($Packet.expires_at) | Out-Null
}
function Read-ContextPackets([string]$Root) {
    $result=@()
    if(Test-Path -LiteralPath $Root){if((Get-Item -LiteralPath $Root).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'CONTEXT_LINK_BLOCKED'}}
    if(-not(Test-Path -LiteralPath $Root)){return $result}
    # Strict three-level layout; never recursively traverse reparse points.
    foreach($project in Get-ChildItem -LiteralPath $Root -Directory){
        if($project.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'CONTEXT_LINK_BLOCKED'}
        if(-not(Test-ContextId $project.Name)){throw 'CONTEXT_LAYOUT_INVALID'}
        foreach($task in Get-ChildItem -LiteralPath $project.FullName -Directory){
            if($task.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'CONTEXT_LINK_BLOCKED'}
            if(-not(Test-ContextId $task.Name)){throw 'CONTEXT_LAYOUT_INVALID'}
            foreach($file in Get-ChildItem -LiteralPath $task.FullName -File){
                if($file.Attributes -band [IO.FileAttributes]::ReparsePoint -or $file.Length -gt 131072 -or $file.Name -cnotmatch '^[a-f0-9]{64}\.json$'){throw 'CONTEXT_FILE_INVALID'}
                $id=[IO.Path]::GetFileNameWithoutExtension($file.Name)
                if((Get-FileHash -LiteralPath $file.FullName).Hash.ToLower() -ne $id){throw 'CONTEXT_INTEGRITY_FAILED'}
                $text=[IO.File]::ReadAllText($file.FullName);$packet=ConvertFrom-ContextJson $text
                Assert-ContextPacket $packet
                if($packet.project_id -ne $project.Name -or $packet.task_id -ne $task.Name){throw 'CONTEXT_PATH_ID_MISMATCH'}
                if(-not $packet.captured_at){throw 'CONTEXT_CAPTURE_TIME_MISSING'}
                $result+=@{id=$id;packet=$packet;path=$file.FullName;text=$text;relative=$project.Name+'/'+$task.Name+'/'+$file.Name}
            }
        }
    }
    $map=@{}
    foreach($p in $result){$map[$p.id]=$p}
    foreach($p in $result){
        foreach($parent in @($p.packet.parents)){
            if(-not $map.ContainsKey($parent) -or $map[$parent].packet.project_id -ne $p.packet.project_id -or $map[$parent].packet.task_id -ne $p.packet.task_id){throw 'CONTEXT_PARENT_GRAPH_INVALID'}
        }
    }
    return $result
}
function New-ContextPacket($Draft,[string]$Root,[string]$Rules) {
    Assert-ContextPacket $Draft
    Read-ContextPackets $Root | Out-Null
    # Copy only the contract fields: unexpected fields cannot smuggle raw sessions into packets.
    $packet=[ordered]@{}
    foreach($key in @('schema','project_id','task_id','goal','latest_request','scope','constraints','decisions','assumptions','completed','sources','local_only','blockers','failed_attempts','next_steps','dependencies','author','data_class','reviewed','parents','expires_at')){$packet[$key]=$Draft.$key}
    $packet.captured_at=[DateTimeOffset]::UtcNow.ToString('o')
    $text=$packet | ConvertTo-Json -Depth 12 -Compress
    if([Text.Encoding]::UTF8.GetByteCount($text) -gt 131072){throw 'CONTEXT_SIZE_LIMIT'}
    Test-ContextText $text $Rules
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$id=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))).Replace('-','').ToLower()}finally{$sha.Dispose()}
    $dir=Join-Path (Join-Path $Root $Draft.project_id) $Draft.task_id
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    foreach($path in @($Root,(Join-Path $Root $Draft.project_id),$dir)){if((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'CONTEXT_LINK_BLOCKED'}}
    foreach($parent in @($Draft.parents)){if(-not(Test-Path -LiteralPath (Join-Path $dir ($parent+'.json')))){throw 'CONTEXT_PARENT_NOT_FOUND'}}
    $path=Join-Path $dir ($id+'.json')
    # Exclusive create; filename is the content hash, never overwrite.
    $stream=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{$bytes=[Text.Encoding]::UTF8.GetBytes($text);$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
    return @{id=$id;path=$path;state='CAPTURED'}
}
function Get-ContextIndex([string]$Root,[string]$Project) {
    if(-not(Test-ContextId $Project)){throw 'CONTEXT_PROJECT_REQUIRED'}
    $packets=@(Read-ContextPackets $Root | Where-Object {$_.packet.project_id -eq $Project})
    $tasks=@()
    foreach($group in @($packets | Group-Object {$_.packet.task_id})){
        $parents=@($group.Group | ForEach-Object {$_.packet.parents} | Select-Object -Unique)
        $heads=@($group.Group | Where-Object {$parents -notcontains $_.id})
        $tasks+=@{task_id=$group.Name;heads=@($heads | ForEach-Object {$_.id});versions=$group.Count}
    }
    return @{project_id=$Project;tasks=@($tasks)}
}
function Resolve-ContextPacket([string]$Root,[string]$Project,[string]$Task,[string]$Id) {
    $index=Get-ContextIndex $Root $Project
    if(-not $Task){if($index.tasks.Count -ne 1){throw 'CONTEXT_TASK_AMBIGUOUS_OR_MISSING'};$Task=$index.tasks[0].task_id}
    if(-not(Test-ContextId $Task)){throw 'CONTEXT_TASK_INVALID'}
    $entry=@($index.tasks | Where-Object {$_.task_id -eq $Task})
    if($entry.Count -ne 1){throw 'CONTEXT_TASK_MISSING'}
    if(-not $Id){if($entry[0].heads.Count -ne 1){throw 'CONTEXT_VERSION_CONFLICT'};$Id=$entry[0].heads[0]}
    $selected=@(Read-ContextPackets $Root | Where-Object {$_.packet.project_id -eq $Project -and $_.packet.task_id -eq $Task -and $_.id -eq $Id})
    if($selected.Count -ne 1){throw 'CONTEXT_VERSION_MISSING'}
    if([DateTimeOffset]::Parse($selected[0].packet.expires_at) -le [DateTimeOffset]::UtcNow){throw 'CONTEXT_EXPIRED: revalidate sources and capture a new version'}
    return $selected[0]
}
function Sync-ContextPackets([string]$Repo,[string]$Cache,[ValidateSet('collect','deploy')][string]$Direction,[string]$Rules) {
    $remote=Join-Path $Repo 'contexts'
    $src=if($Direction -eq 'collect'){$Cache}else{$remote};$dst=if($Direction -eq 'collect'){$remote}else{$Cache}
    $packets=@(Read-ContextPackets $src)
    # Validate whole batch before any copy, including receiver existing versions.
    $existing=@(Read-ContextPackets $dst)
    foreach($p in @($packets)+@($existing)){Test-ContextText $p.text $Rules}
    foreach($p in $packets){
        $target=Join-Path $dst $p.relative
        if(-not(Test-Path -LiteralPath $target)){
            $dir=Split-Path -Parent $target;New-Item -ItemType Directory -Force -Path $dir | Out-Null
            foreach($path in @($dst,(Split-Path -Parent $dir),$dir)){if((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'CONTEXT_LINK_BLOCKED'}}
            $stream=[IO.File]::Open($target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            try{$bytes=[IO.File]::ReadAllBytes($p.path);$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
        }
    }
    Write-Host ("context_transfer={0}; packets={1}; loaded=PENDING; resumed=PENDING" -f $Direction,$packets.Count)
    if(-not $packets.Count){Write-Host 'CONTEXT_NOT_CAPTURED: this command cannot read the current chat'}
}
