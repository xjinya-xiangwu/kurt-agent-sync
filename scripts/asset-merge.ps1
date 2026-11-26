# Content-based synchronization. Baseline is local device state, never committed.
# v0.4 (2026-10-15): Obsidian-inspired conflict handling, driven by routes.json:
#   - CONFLICT variants are archived to ~/.agent-sync/arbitration/<ts>/<key>/ (local only,
#     never committed) before any halt; the repo only gets arbitration-index.jsonl (v0.5 P0-1)
#   - section-union: markdown families auto-merge via git merge-file --union, using the
#     baseline snapshot as the merge base (baseline.json only stores hashes, snapshots store
#     content); without a snapshot the file falls back to archive-and-halt
#   - keep-both: remote wins the canonical path, the local variant ships as a suffixed copy
#   - device-local: single-writer families - a non-owner machine defers collection
# Deletion conflicts are NEVER auto-resolved by any policy (absence is never silently propagated).
# v0.5 (2026-10-17, P0-2): decision logic moved to sync-core.ps1 (pure functions, matrix-tested).
. (Join-Path $PSScriptRoot 'sync-core.ps1')
function Get-AssetHash([string]$Path) {
    if (-not(Test-Path -LiteralPath $Path -PathType Leaf)){return $null}
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Get-SyncRoutes([string]$Repo) {
    $routes = @{ defaults = @{ policy = 'archive-and-halt' }; families = @() }
    $routePath = Join-Path $Repo 'routes.json'
    if (Test-Path -LiteralPath $routePath) {
        try {
            $obj = Get-Content -LiteralPath $routePath -Raw | ConvertFrom-Json
            if ($obj.defaults -and $obj.defaults.policy) { $routes.defaults.policy = [string]$obj.defaults.policy }
            if ($obj.families) { $routes.families = @($obj.families) }
        } catch { Write-Host '[routes] routes.json unreadable - falling back to archive-and-halt everywhere' }
    }
    return $routes
}
function Get-FamilyPolicy($Routes, [string]$Key) {
    foreach ($f in $Routes.families) {
        $pat = $f.match
        if (-not $pat) { continue }
        if ($Key -match $pat) {
            $policy = if ($f.policy) { [string]$f.policy } else { [string]$Routes.defaults.policy }
            $owner = if ($f.owner) { [string]$f.owner } else { $null }
            return @{ policy = $policy; owner = $owner }
        }
    }
    return @{ policy = [string]$Routes.defaults.policy; owner = $null }
}
function Get-SnapshotPath([string]$HomePath, [string]$Key) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Key)) } finally { $sha.Dispose() }
    $name = ([BitConverter]::ToString($bytes) -replace '-','').Substring(0,24).ToLower()
    return (Join-Path $HomePath ('.agent-sync/baseline-snapshots/' + $name))
}
# Snapshot cap: merge base only matters for text memory files; skip huge blobs.
function Get-BaseContentPath([string]$HomePath, [string]$Key) {
    $p = Get-SnapshotPath $HomePath $Key
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        if ((Get-Item -LiteralPath $p).Length -le 2MB) { return $p }
    }
    return $null
}
function Save-Snapshot([string]$HomePath, [string]$Key, [string]$SourcePath) {
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { return }
    if ((Get-Item -LiteralPath $SourcePath).Length -gt 2MB) { return }
    $p = Get-SnapshotPath $HomePath $Key
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
    Copy-Item -LiteralPath $SourcePath -Destination $p -Force
}
function Save-AssetBaseline([string]$HomePath, $Base) {
    $baselinePath = Join-Path $HomePath '.agent-sync/baseline.json'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $baselinePath) | Out-Null
    [IO.File]::WriteAllText($baselinePath, ($Base | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
}
# Loser preservation: both variants (plus the merge base when known) are archived LOCALLY so
# nothing is lost, while the repo only receives a content-free index line. v0.5 (2026-10-17, P0-1):
# conflict losers are often L2 private text (memories / health / preferences); committing them
# shipped that text to the remote and broke the product's P-layer red line. Local archive keeps
# "loser never lost"; arbitration-index.jsonl keeps "conflict is traceable" in git history.
function Add-ArbitrationIndex([string]$Repo, [string]$Key, [string]$Ts, [string]$LocalPath, [string]$RemotePath, [string]$BasePath) {
    $indexPath = Join-Path $Repo 'arbitration-index.jsonl'
    # Hash only what actually exists: a missing variant is part of the fact being recorded,
    # and Get-AssetHash cannot take an empty path (deletion conflicts have one side absent).
    $lh = if ($LocalPath -and (Test-Path -LiteralPath $LocalPath -PathType Leaf)) { Get-AssetHash $LocalPath } else { $null }
    $rh = if ($RemotePath -and (Test-Path -LiteralPath $RemotePath -PathType Leaf)) { Get-AssetHash $RemotePath } else { $null }
    $bh = if ($BasePath -and (Test-Path -LiteralPath $BasePath -PathType Leaf)) { Get-AssetHash $BasePath } else { $null }
    $entry = [ordered]@{
        ts      = $Ts
        key     = $Key
        machine = $env:COMPUTERNAME
        local   = $lh
        remote  = $rh
        base    = $bh
    }
    [IO.File]::AppendAllText($indexPath, (($entry | ConvertTo-Json -Compress) + "`n"), (New-Object Text.UTF8Encoding($false))) | Out-Null
}
function Save-ArbitrationArchive([string]$Repo, [string]$Key, [string]$LocalPath, [string]$RemotePath, [string]$HomePath) {
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    $archiveRoot = if ($HomePath) { Join-Path $HomePath '.agent-sync/arbitration' } else { Join-Path ([IO.Path]::GetTempPath()) 'agent-sync-arbitration' }
    $dir = Join-Path $archiveRoot ($ts + '/' + ($Key -replace '[/\\]','__'))
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if ($LocalPath -and (Test-Path -LiteralPath $LocalPath -PathType Leaf)) { Copy-Item -LiteralPath $LocalPath -Destination (Join-Path $dir ('local' + [IO.Path]::GetExtension($LocalPath))) -Force }
    if ($RemotePath -and (Test-Path -LiteralPath $RemotePath -PathType Leaf)) { Copy-Item -LiteralPath $RemotePath -Destination (Join-Path $dir ('remote' + [IO.Path]::GetExtension($RemotePath))) -Force }
    $baseP = if ($HomePath) { Get-BaseContentPath $HomePath $Key } else { $null }
    if ($baseP) { Copy-Item -LiteralPath $baseP -Destination (Join-Path $dir 'base.txt') -Force }
    $readme = "asset conflict archive (local only - never committed)`nkey: $Key`ntime: $ts`nmachine: $env:COMPUTERNAME`nlocal/remote/base are the three variants; arbitrate into the canonical file, this folder stays as local history.`nrepo side gets only arbitration-index.jsonl (hashes, no content).`n"
    [IO.File]::WriteAllText((Join-Path $dir 'README.txt'), $readme, (New-Object Text.UTF8Encoding($false)))
    Add-ArbitrationIndex -Repo $Repo -Key $Key -Ts $ts -LocalPath $LocalPath -RemotePath $RemotePath -BasePath $baseP
    return $dir
}
# Three-way union on the merge base; rewrites nothing outside $WorkDir on failure.
# git merge-file without -p rewrites the FIRST path in place; --union keeps both sides
# instead of markers (never a silent single-side pick). Pure byte-level: UTF-8 Chinese safe.
function Invoke-SectionUnion([string]$LocalPath, [string]$BasePath, [string]$RemotePath, [string]$WorkDir) {
    $cur = Join-Path $WorkDir 'merged.md'
    Copy-Item -LiteralPath $LocalPath -Destination $cur -Force
    & git merge-file --union -- $cur $BasePath $RemotePath 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    if (-not (Test-Path -LiteralPath $cur -PathType Leaf)) { return $null }
    if ((Get-Item -LiteralPath $cur).Length -eq 0) { return $null }
    return $cur
}
# Binary conflict: remote keeps the canonical path, the local variant survives under a
# timestamped suffix on BOTH sides so it ships and deploys to the other machine.
function Invoke-KeepBoth([string]$LocalPath, [string]$RemotePath) {
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    $stem = [IO.Path]::GetFileNameWithoutExtension($LocalPath)
    $ext = [IO.Path]::GetExtension($LocalPath)
    $variant = Join-Path (Split-Path -Parent $LocalPath) ($stem + '.conflict-' + $ts + '.local' + $ext)
    Copy-Item -LiteralPath $LocalPath -Destination $variant -Force
    Copy-Item -LiteralPath $RemotePath -Destination $LocalPath -Force
    return $variant
}
# Returns @{ conflicts; auto_merged; keep_both; deferred; baseline } - baseline maps keys to
# reconciled hashes the caller must fold into $base (union/keep-both converge both sides).
function Resolve-AssetConflict([string]$Repo, [string]$HomePath, [string]$Direction, [string]$Key, [string]$LocalPath, [string]$RemotePath, $Routes, $WarnedOss) {
    $out = @{ conflicts = @(); auto_merged = @(); keep_both = @(); deferred = @(); baseline = @{} }
    $pol = Get-FamilyPolicy $Routes $Key
    $localExists = Test-Path -LiteralPath $LocalPath -PathType Leaf
    $remoteExists = Test-Path -LiteralPath $RemotePath -PathType Leaf

    if (-not ($localExists -and $remoteExists)) {
        $out.conflicts += $Key
        Save-ArbitrationArchive -Repo $Repo -Key $Key -LocalPath $LocalPath -RemotePath $RemotePath -HomePath $HomePath | Out-Null
        return $out
    }

    if ($pol.policy -eq 'section-union') {
        $baseP = Get-BaseContentPath $HomePath $Key
        if ($baseP) {
            $work = Join-Path ([IO.Path]::GetTempPath()) ('asset-merge-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path $work | Out-Null
            try {
                $merged = Invoke-SectionUnion -LocalPath $LocalPath -BasePath $baseP -RemotePath $RemotePath -WorkDir $work
                if ($merged) {
                    Copy-Item -LiteralPath $merged -Destination $LocalPath -Force
                    Copy-Item -LiteralPath $merged -Destination $RemotePath -Force
                    $h = Get-AssetHash $LocalPath
                    $out.baseline[$Key] = $h
                    Save-Snapshot -HomePath $HomePath -Key $Key -SourcePath $LocalPath
                    $out.auto_merged += $Key
                    Write-Host ("[merge] section-union resolved: {0} (union shipped, pre-merge variants in git history)" -f $Key)
                    return $out
                }
            } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
        }
        Write-Host ("[merge] no baseline snapshot for {0} - cannot union safely, archiving variants" -f $Key)
        $out.conflicts += $Key
        Save-ArbitrationArchive -Repo $Repo -Key $Key -LocalPath $LocalPath -RemotePath $RemotePath -HomePath $HomePath | Out-Null
        return $out
    }

    if ($pol.policy -eq 'keep-both') {
        $variant = Invoke-KeepBoth -LocalPath $LocalPath -RemotePath $RemotePath
        $repoVariant = Join-Path (Split-Path -Parent $RemotePath) (Split-Path -Leaf $variant)
        Copy-Item -LiteralPath $variant -Destination $repoVariant -Force
        $leaf = Split-Path -Leaf $variant
        $prefix = if ($Key.Contains('/')) { $Key.Substring(0, $Key.LastIndexOf('/') + 1) } else { '' }
        $out.baseline[$Key] = Get-AssetHash $LocalPath
        $out.baseline[$prefix + $leaf] = Get-AssetHash $variant
        Save-Snapshot -HomePath $HomePath -Key $Key -SourcePath $LocalPath
        Save-Snapshot -HomePath $HomePath -Key ($prefix + $leaf) -SourcePath $variant
        $out.keep_both += $Key
        Write-Host ("[merge] keep-both applied: {0} (canonical=remote, local variant shipped)" -f $Key)
        return $out
    }

    if ($pol.policy -eq 'device-local') {
        if ($Direction -eq 'collect' -and $pol.owner -and $pol.owner -ne $env:COMPUTERNAME) {
            $out.deferred += $Key
            Write-Host ("[merge] device-local: {0} owned by {1} - local edits NOT collected (single-writer)" -f $Key, $pol.owner)
            return $out
        }
        Write-Host ("[merge] device-local conflict on {0} (writer machine) - archiving variants" -f $Key)
        $out.conflicts += $Key
        Save-ArbitrationArchive -Repo $Repo -Key $Key -LocalPath $LocalPath -RemotePath $RemotePath -HomePath $HomePath | Out-Null
        return $out
    }

    if ($pol.policy -eq 'oss-redirect') {
        if (-not $WarnedOss.ContainsKey($Key)) {
            $WarnedOss[$Key] = $true
            Write-Host ("[merge] oss-redirect not wired yet (D13 OSS channel) - falling back to archive-and-halt: {0}" -f $Key)
        }
    }

    $out.conflicts += $Key
    Save-ArbitrationArchive -Repo $Repo -Key $Key -LocalPath $LocalPath -RemotePath $RemotePath -HomePath $HomePath | Out-Null
    return $out
}
# Returns @{ conflicts; auto_merged; keep_both; deferred; copied } for sync-log observability.
function Merge-AgentAssets([string]$Repo,[string]$HomePath,[ValidateSet('collect','deploy')][string]$Direction) {
    $baselinePath=Join-Path $HomePath '.agent-sync/baseline.json'
    $base=@{}
    if(Test-Path -LiteralPath $baselinePath){
        $obj=Get-Content -LiteralPath $baselinePath -Raw | ConvertFrom-Json
        foreach($p in $obj.PSObject.Properties){$base[$p.Name]=$p.Value}
    }
    $routes = Get-SyncRoutes $Repo
    $warnedOss = @{}
    $pairs=@(@('zcode/memories-projects','.zcode/cli/memories/projects'),@('codex/memories','.codex/memories'),@('projects/workspace-default','.zcode/workspace/default'))
    $plan=@();$conflicts=@();$autoMerged=@();$keepBoth=@();$deferred=@()
    foreach($pair in $pairs){
        $remoteRoot=Join-Path $Repo $pair[0];$localRoot=Join-Path $HomePath $pair[1];$names=@{}
        foreach($root in @($remoteRoot,$localRoot)){
            if(Test-Path -LiteralPath $root){
                # Do not traverse nested repositories, reparse points or private/runtime folders.
                $queue=New-Object 'System.Collections.Generic.Queue[string]';$queue.Enqueue($root)
                while($queue.Count){
                    $dir=$queue.Dequeue()
                    foreach($f in Get-ChildItem -LiteralPath $dir -Force){
                        if($f.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
                        $rel=$f.FullName.Substring($root.Length).TrimStart('\','/') -replace '\\','/'
                        if($rel -match '(^|/)(\.git|private|secrets?|sessions?|archived_sessions|node_modules|__pycache__|\.venv|\.cache|ai-coldstart|Agent-sync|\.zcode)(/|$)'){continue}
                        if($f.PSIsContainer){if(-not(Test-Path -LiteralPath (Join-Path $f.FullName '.git'))){$queue.Enqueue($f.FullName)};continue}
                        if($rel -match '(^|/)(\.env|auth.json|credentials.json|provider_config.json|\.gitkeep)$|\.(env|key|pem|pfx|p12|dec|sqlite|log)$|qrcode|(^|/)nul$'){continue}
                        $names[$rel]=$true
                    }
                }
            }
        }
        foreach($name in $names.Keys){
            $key=$pair[0]+'/'+$name;$local=Join-Path $localRoot $name;$remote=Join-Path $remoteRoot $name
            $lh=Get-AssetHash $local;$rh=Get-AssetHash $remote
            $decision=Get-AssetDecision $base[$key] $lh $rh
            if($decision -eq 'CONFLICT'){
                $r = Resolve-AssetConflict -Repo $Repo -HomePath $HomePath -Direction $Direction -Key $key -LocalPath $local -RemotePath $remote -Routes $routes -WarnedOss $warnedOss
                foreach($k in $r.baseline.Keys){ $base[$k] = $r.baseline[$k] }
                $conflicts += $r.conflicts; $autoMerged += $r.auto_merged; $keepBoth += $r.keep_both; $deferred += $r.deferred
                continue
            }
            if(($Direction -eq 'collect' -and $decision -eq 'UPLOAD') -or ($Direction -eq 'deploy' -and $decision -eq 'DOWNLOAD')){
                $src=if($Direction -eq 'collect'){$local}else{$remote};$dst=if($Direction -eq 'collect'){$remote}else{$local}
                $plan+=@{src=$src;dst=$dst;key=$key;hash=$rh}
            }
            if($decision -eq 'SAME' -and $lh){
                $base[$key]=$lh
                # Self-heal missing snapshots so section-union has a merge base next time.
                if(-not (Test-Path -LiteralPath (Get-SnapshotPath $HomePath $key) -PathType Leaf)){
                    $src=if(Test-Path -LiteralPath $local -PathType Leaf){$local}else{$remote}
                    Save-Snapshot -HomePath $HomePath -Key $key -SourcePath $src
                }
            }
        }
    }
    foreach($op in $plan){
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $op.dst) | Out-Null
        Copy-Item -LiteralPath $op.src -Destination $op.dst -Force
        if($Direction -eq 'deploy'){$base[$op.key]=$op.hash; Save-Snapshot -HomePath $HomePath -Key $op.key -SourcePath $op.dst}
    }
    if($conflicts.Count){ throw ('ASSET_CONFLICT: variants archived under ~/.agent-sync/arbitration/ (local); inspect: '+($conflicts -join ', ')) }
    # collect 侧 union/keep-both 已把双端收敛到同一内容，基线必须立即落盘——否则同轮 deploy 会拿旧基线再次误判 CONFLICT。
    # 常规 UPLOAD 不动基线（旧内容仍是真 merge base）。
    if($Direction -eq 'deploy' -or $autoMerged.Count -or $keepBoth.Count){ Save-AssetBaseline $HomePath $base }
    return @{ conflicts=@($conflicts); auto_merged=@($autoMerged); keep_both=@($keepBoth); deferred=@($deferred); copied=@($plan).Count }
}
