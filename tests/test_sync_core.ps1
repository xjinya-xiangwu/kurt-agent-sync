# sync-core decision matrix test (v0.5 / P0-2)
# 目的：把"三方状态 → 决策"的完整矩阵钉死，防止后续重构悄悄改变同步语义。
# 纯函数测试：不建仓库、不建家目录、不碰文件系统。
param([string]$WorkRoot = '')
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'scripts/sync-core.ps1')

$script:pass = 0
function Assert-Decision([string]$Label, $Base, $Local, $Remote, [string]$Expect) {
    $d = Get-AssetDecision $Base $Local $Remote
    $detail = Get-AssetDecisionDetail $Base $Local $Remote
    if ($d -ne $Expect) { throw "FAIL [$Label] expected $Expect, got $d (reason=$($detail.reason))" }
    if ($detail.decision -ne $d) { throw "FAIL [$Label] Detail.decision ($($detail.decision)) != Get-AssetDecision ($d)" }
    if (-not $detail.reason) { throw "FAIL [$Label] Detail.reason empty" }
    $script:pass++
    Write-Host ("PASS {0,-34} -> {1,-8} ({2})" -f $Label, $d, $detail.reason)
}

# --- 三方都存在 ---
Assert-Decision 'base=local=remote'                    'A' 'A' 'A' 'SAME'
Assert-Decision 'local unchanged, remote moved'        'A' 'A' 'B' 'DOWNLOAD'
Assert-Decision 'remote unchanged, local moved'        'A' 'B' 'A' 'UPLOAD'
Assert-Decision 'both moved, divergent'                'A' 'B' 'C' 'CONFLICT'

# --- 删除型（永不自动传播）---
Assert-Decision 'local deleted, remote present'        'A' $null 'A' 'CONFLICT'
Assert-Decision 'remote deleted, local present'        'A' 'A' $null 'CONFLICT'
Assert-Decision 'local deleted, remote unchanged too'  'A' $null 'A' 'CONFLICT'
Assert-Decision 'both deleted (consensus, no action)'  'A' $null $null 'SAME'
$bd = Get-AssetDecisionDetail 'A' $null $null
if ($bd.reason -ne 'both-absent') { throw "FAIL [both-deleted reason] expected both-absent, got $($bd.reason)" }
$script:pass++
Write-Host 'PASS both-deleted reason is both-absent'

# --- 首次出现（无 base）---
Assert-Decision 'no base, local only'                  $null 'A' $null 'UPLOAD'
Assert-Decision 'no base, remote only'                 $null $null 'A' 'DOWNLOAD'
Assert-Decision 'no base, both new identical'          $null 'A' 'A' 'SAME'
Assert-Decision 'no base, both new divergent'          $null 'A' 'B' 'CONFLICT'
Assert-Decision 'no base, neither side'                $null $null $null 'SAME'

# --- 幂等性：同一输入重复调用结果稳定（防止未来引入隐藏状态）---
$r1 = Get-AssetDecision 'A' 'B' 'C'; $r2 = Get-AssetDecision 'A' 'B' 'C'
if ($r1 -ne $r2) { throw "FAIL [idempotent] $r1 != $r2" }
$script:pass++
Write-Host "PASS idempotent decision"

# --- 单向性：决策不应依赖参数求值顺序以外的外部状态 ---
$h1 = Get-AssetDecision 'X' 'Y' 'Z'
$h2 = Get-AssetDecision 'X' 'Y' 'Z'
if ($h1 -ne $h2) { throw 'FAIL [purity] decision changed between calls' }
$script:pass++
Write-Host 'PASS pure function (no hidden state)'

Write-Host ("ALL_SYNC_CORE_TESTS_PASS ({0} assertions)" -f $script:pass)
