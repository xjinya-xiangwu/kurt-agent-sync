# v0.4 asset-merge policy tests: section-union / keep-both / device-local /
# arbitration archive / deletion never auto-resolved / snapshot self-heal.
param([Parameter(Mandatory=$true)][string]$WorkRoot)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'scripts/asset-merge.ps1')
$root = Join-Path $WorkRoot ('am-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $root | Out-Null

function Assert-True([bool]$Cond, [string]$Label) {
    if (-not $Cond) { throw "FAIL $Label" }
    Write-Host "PASS $Label"
}
function New-Fixture([string]$Name) {
    $case = Join-Path $root $Name
    $fx = @{ repo = Join-Path $case 'repo'; home = Join-Path $case 'home' }
    New-Item -ItemType Directory -Force -Path (Join-Path $fx.repo 'zcode/memories-projects/proj') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $fx.home '.zcode/cli/memories/projects/proj') | Out-Null
    return $fx
}
function Set-ContentUtf8([string]$Path, [string]$Text) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}
function Write-Baseline([string]$HomePath, [hashtable]$Map) {
    $obj = [ordered]@{}
    foreach ($k in $Map.Keys) { $obj[$k] = $Map[$k] }
    $p = Join-Path $HomePath '.agent-sync/baseline.json'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
    [IO.File]::WriteAllText($p, ($obj | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
}
function Write-Routes([string]$Repo, [string]$Json) {
    Set-ContentUtf8 (Join-Path $Repo 'routes.json') $Json
}
$Base = "# Memory`n## Facts`nfact-1`n"
$UnionRoutes = '{"schema":"agent-sync-routes/1","defaults":{"policy":"archive-and-halt"},"families":[{"match":"^zcode/memories-projects/.+\\.md$","policy":"section-union"}]}'
$Key = 'zcode/memories-projects/proj/MEMORY.md'

# T1: section-union merges both sides' appended facts; baseline+snapshot converge.
$fx = New-Fixture 't1'
$repoM = Join-Path $fx.repo 'zcode/memories-projects/proj/MEMORY.md'
$homeM = Join-Path $fx.home '.zcode/cli/memories/projects/proj/MEMORY.md'
Set-ContentUtf8 $repoM $Base; Set-ContentUtf8 $homeM $Base
$baseHash = (Get-FileHash $homeM -Algorithm SHA256).Hash
Write-Baseline $fx.home @{ $Key = $baseHash }
Save-Snapshot -HomePath $fx.home -Key $Key -SourcePath $homeM
Set-ContentUtf8 $repoM ($Base + "fact-remote`n")
Set-ContentUtf8 $homeM ($Base + "fact-local`n")
Write-Routes $fx.repo $UnionRoutes
$res = Merge-AgentAssets -Repo $fx.repo -HomePath $fx.home -Direction collect
$mergedHome = [IO.File]::ReadAllText($homeM)
$mergedRepo = [IO.File]::ReadAllText($repoM)
Assert-True ($mergedHome -match 'fact-local' -and $mergedHome -match 'fact-remote' -and $mergedHome -match 'fact-1') 'T1 union keeps base + both sides (home)'
Assert-True ($mergedRepo -eq $mergedHome) 'T1 repo copy converged with home'
Assert-True (@($res.auto_merged).Count -eq 1 -and @($res.conflicts).Count -eq 0) 'T1 result counts'
Assert-True ((Get-Content (Join-Path $fx.home '.agent-sync/baseline.json') -Raw) -match [regex]::Escape((Get-FileHash $homeM -Algorithm SHA256).Hash)) 'T1 baseline persisted at collect'

# T2: section-union without baseline snapshot falls back to archive-and-halt (+archive exists).
$fx = New-Fixture 't2'
$repoM = Join-Path $fx.repo 'zcode/memories-projects/proj/MEMORY.md'
$homeM = Join-Path $fx.home '.zcode/cli/memories/projects/proj/MEMORY.md'
Set-ContentUtf8 $repoM $Base; Set-ContentUtf8 $homeM $Base
$baseHash = (Get-FileHash $homeM -Algorithm SHA256).Hash
Write-Baseline $fx.home @{ $Key = $baseHash }
Set-ContentUtf8 $repoM ($Base + "fact-remote`n")
Set-ContentUtf8 $homeM ($Base + "fact-local`n")
Write-Routes $fx.repo $UnionRoutes
$threw = $false
try { Merge-AgentAssets -Repo $fx.repo -HomePath $fx.home -Direction collect | Out-Null } catch { $threw = ($_.Exception.Message -match 'ASSET_CONFLICT') }
Assert-True $threw 'T2 no-snapshot conflict halts'
$archived = @(Get-ChildItem (Join-Path $fx.home '.agent-sync/arbitration') -Recurse -File | ForEach-Object { $_.Name })
Assert-True (($archived -match '^local') -and ($archived -match '^remote') -and ($archived -contains 'README.txt')) 'T2 arbitration archive (LOCAL) holds local/remote/README'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $fx.repo '_arbitration'))) 'T2 repo gets NO _arbitration content (P0-1)'
$idxPath = Join-Path $fx.repo 'arbitration-index.jsonl'
Assert-True (Test-Path -LiteralPath $idxPath) 'T2 repo gets content-free index'
$idxLine = Get-Content -LiteralPath $idxPath -Raw | ConvertFrom-Json
$idxFields = @($idxLine.PSObject.Properties.Name)
Assert-True (($idxLine.key -eq $Key) -and $idxLine.local -and ($idxFields -notcontains 'content') -and ($idxFields -notcontains 'local_path')) 'T2 index carries key+hashes only'

# T3: keep-both on binary - remote wins canonical, local variant shipped on both sides.
$fx = New-Fixture 't3'
$repoP = Join-Path $fx.repo 'zcode/memories-projects/proj/attach.pptx'
$homeP = Join-Path $fx.home '.zcode/cli/memories/projects/proj/attach.pptx'
Set-ContentUtf8 $repoP 'orig-pptx'; Set-ContentUtf8 $homeP 'orig-pptx'
$baseHash = (Get-FileHash $homeP -Algorithm SHA256).Hash
Write-Baseline $fx.home @{ 'zcode/memories-projects/proj/attach.pptx' = $baseHash }
Save-Snapshot -HomePath $fx.home -Key 'zcode/memories-projects/proj/attach.pptx' -SourcePath $homeP
Set-ContentUtf8 $repoP 'remote-pptx'
Set-ContentUtf8 $homeP 'local-pptx'
Write-Routes $fx.repo '{"schema":"agent-sync-routes/1","defaults":{"policy":"archive-and-halt"},"families":[{"match":"\\.(pptx)$","policy":"keep-both"}]}'
$res = Merge-AgentAssets -Repo $fx.repo -HomePath $fx.home -Direction collect
Assert-True (([IO.File]::ReadAllText($homeP)) -eq 'remote-pptx') 'T3 canonical path holds remote version'
$variantRepo = @(Get-ChildItem (Join-Path $fx.repo 'zcode/memories-projects/proj') -Filter '*.conflict-*.local.pptx')
$variantHome = @(Get-ChildItem (Join-Path $fx.home '.zcode/cli/memories/projects/proj') -Filter '*.conflict-*.local.pptx')
Assert-True ($variantRepo.Count -eq 1 -and $variantHome.Count -eq 1 -and ([IO.File]::ReadAllText($variantRepo[0].FullName)) -eq 'local-pptx') 'T3 local variant preserved both sides'
Assert-True (@($res.keep_both).Count -eq 1 -and @($res.conflicts).Count -eq 0) 'T3 result counts'

# T4: device-local on a non-owner machine defers collection (repo untouched).
$fx = New-Fixture 't4'
$repoM = Join-Path $fx.repo 'zcode/memories-projects/proj/MEMORY.md'
$homeM = Join-Path $fx.home '.zcode/cli/memories/projects/proj/MEMORY.md'
Set-ContentUtf8 $repoM $Base; Set-ContentUtf8 $homeM $Base
$baseHash = (Get-FileHash $homeM -Algorithm SHA256).Hash
Write-Baseline $fx.home @{ $Key = $baseHash }
Save-Snapshot -HomePath $fx.home -Key $Key -SourcePath $homeM
Set-ContentUtf8 $repoM ($Base + "fact-remote`n")
Set-ContentUtf8 $homeM ($Base + "fact-local`n")
Write-Routes $fx.repo ('{"schema":"agent-sync-routes/1","defaults":{"policy":"archive-and-halt"},"families":[{"match":"^zcode/memories-projects/.+\\.md$","policy":"device-local","owner":"OTHER-MACHINE"}]}')
$res = Merge-AgentAssets -Repo $fx.repo -HomePath $fx.home -Direction collect
Assert-True (([IO.File]::ReadAllText($repoM)) -eq ($Base + "fact-remote`n")) 'T4 non-owner local edit NOT collected'
Assert-True (@($res.deferred).Count -eq 1 -and @($res.conflicts).Count -eq 0) 'T4 deferred recorded'

# T5: deletion conflicts are never auto-resolved, even for section-union families.
$fx = New-Fixture 't5'
$repoM = Join-Path $fx.repo 'zcode/memories-projects/proj/MEMORY.md'
$homeM = Join-Path $fx.home '.zcode/cli/memories/projects/proj/MEMORY.md'
Set-ContentUtf8 $repoM $Base; Set-ContentUtf8 $homeM $Base
$baseHash = (Get-FileHash $homeM -Algorithm SHA256).Hash
Write-Baseline $fx.home @{ $Key = $baseHash }
Save-Snapshot -HomePath $fx.home -Key $Key -SourcePath $homeM
Set-ContentUtf8 $repoM ($Base + "fact-remote`n")
Remove-Item -LiteralPath $homeM -Force
Write-Routes $fx.repo $UnionRoutes
$threw = $false
try { Merge-AgentAssets -Repo $fx.repo -HomePath $fx.home -Direction collect | Out-Null } catch { $threw = ($_.Exception.Message -match 'ASSET_CONFLICT') }
Assert-True $threw 'T5 deletion conflict still halts (never silently propagated)'

# T6: SAME decision self-heals a missing baseline snapshot.
$fx = New-Fixture 't6'
$repoM = Join-Path $fx.repo 'zcode/memories-projects/proj/MEMORY.md'
$homeM = Join-Path $fx.home '.zcode/cli/memories/projects/proj/MEMORY.md'
Set-ContentUtf8 $repoM $Base; Set-ContentUtf8 $homeM $Base
$baseHash = (Get-FileHash $homeM -Algorithm SHA256).Hash
Write-Baseline $fx.home @{ $Key = $baseHash }
Write-Routes $fx.repo $UnionRoutes
Merge-AgentAssets -Repo $fx.repo -HomePath $fx.home -Direction collect | Out-Null
Assert-True (Test-Path -LiteralPath (Get-SnapshotPath $fx.home $Key) -PathType Leaf) 'T6 snapshot self-healed on SAME'

# T7: missing routes.json falls back to archive-and-halt everywhere (safe default).
$fx = New-Fixture 't7'
$repoM = Join-Path $fx.repo 'zcode/memories-projects/proj/MEMORY.md'
$homeM = Join-Path $fx.home '.zcode/cli/memories/projects/proj/MEMORY.md'
Set-ContentUtf8 $repoM $Base; Set-ContentUtf8 $homeM $Base
$baseHash = (Get-FileHash $homeM -Algorithm SHA256).Hash
Write-Baseline $fx.home @{ $Key = $baseHash }
Save-Snapshot -HomePath $fx.home -Key $Key -SourcePath $homeM
Set-ContentUtf8 $repoM ($Base + "fact-remote`n")
Set-ContentUtf8 $homeM ($Base + "fact-local`n")
$threw = $false
try { Merge-AgentAssets -Repo $fx.repo -HomePath $fx.home -Direction collect | Out-Null } catch { $threw = ($_.Exception.Message -match 'ASSET_CONFLICT') }
Assert-True $threw 'T7 default policy archives and halts without routes.json'

Write-Host 'ALL_ASSET_MERGE_TESTS_PASS'
