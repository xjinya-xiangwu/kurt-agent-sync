# M-S3 setup-mcp.ps1 扩端测试：8 端合并纪律、既有键优先、codex 托管段幂等、PS5.1 空数组往返守卫。
# 用法: powershell -File tests\test_setup_mcp.ps1 -WorkRoot <临时目录>
# 原理：进程内以 -HomeDir 指到假 home（PS5.1 的 $HOME 读系统 profile，环境变量重定向无效）、
#       APPDATA 临时指到假目录，跑 setup-mcp.ps1 全端，断言假 home 下的产物。
param([Parameter(Mandatory=$true)][string]$WorkRoot)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$fakeHome = Join-Path $WorkRoot ('mcp-home-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path (Join-Path $fakeHome '.cursor') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $fakeHome '.zcode\cli') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $fakeHome '.codex') | Out-Null

# 预置：cursor 既有同名键（必须原样保留）+ zcode 含空数组/单元数组/中文（PS5.1 往返守卫靶子）+ codex 既有段
[IO.File]::WriteAllText((Join-Path $fakeHome '.cursor\mcp.json'), '{"mcpServers": {"lark-mcp": {"command": "USER-OWN-VALUE", "args": ["1"]}}}')
$zh = '{"mcp": {"servers": {"keepme": {"type": "http", "url": "https://x.test", "tags": [], "memo": "中文备注", "list": ["只此一项"]}}}}'
[IO.File]::WriteAllText((Join-Path $fakeHome '.zcode\cli\config.json'), $zh, (New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText((Join-Path $fakeHome '.codex\config.toml'), "[mcp_servers]`r`n`r`n[mcp_servers.lark-mcp]`r`ncommand = 'USER-OWN-VALUE'`r`n")

$prevAppData = $env:APPDATA
$prevPat = $env:GITHUB_MCP_PAT
$prevToken = $env:BAIDU_PAN_MCP_TOKEN
try {
    $env:APPDATA = Join-Path $fakeHome 'AppData\Roaming'
    $env:GITHUB_MCP_PAT = $null
    $env:BAIDU_PAN_MCP_TOKEN = $null
    & (Join-Path $repo 'setup-mcp.ps1') -Targets cursor,vscode,opencode,claude,zcode,codex,workbuddy,kimi -IncludeOptional -HomeDir $fakeHome | Out-Null

    function Read-J([string]$p) { [IO.File]::ReadAllText($p) | ConvertFrom-Json }

    # 1) cursor：既有键原样保留 + 注册表新键注入 + 占位符不被静默展开
    $cursor = Read-J (Join-Path $fakeHome '.cursor\mcp.json')
    if ($cursor.mcpServers.'lark-mcp'.command -ne 'USER-OWN-VALUE') { throw 'cursor: existing key was overwritten' }
    if (-not $cursor.mcpServers.huggingface -or $cursor.mcpServers.huggingface.type -ne 'http') { throw 'cursor: registry key not merged' }
    if ($cursor.mcpServers.'baidu-pan'.headers.Authorization -ne 'Bearer ${BAIDU_PAN_MCP_TOKEN}') { throw 'placeholder was expanded unexpectedly' }
    Write-Host 'PASS cursor merge (existing keys win + registry inject + literal placeholder)'

    # 2) zcode：嵌套 mcp.servers + 空数组/单元数组/中文往返不丢（PS5.1 折叠坑的针对性回归）
    $z = Read-J (Join-Path $fakeHome '.zcode\cli\config.json')
    $keep = $z.mcp.servers.keepme
    if ($keep.memo -ne '中文备注') { throw 'zcode: Chinese mangled' }
    if (-not $keep.tags -is [array] -or $keep.tags.Count -ne 0) { throw 'zcode: empty array collapsed (round-trip guard miss)' }
    if (-not $keep.list -is [array] -or $keep.list.Count -ne 1) { throw 'zcode: single-element array collapsed' }
    if (-not $z.mcp.servers.'lark-mcp') { throw 'zcode: registry key not merged' }
    Write-Host 'PASS zcode nested merge + PS5.1 array round-trip guard'

    # 3) opencode：local=command 数组
    $oc = Read-J (Join-Path $fakeHome '.config\opencode\opencode.json')
    $lark = $oc.mcp.'lark-mcp'
    if ($lark.type -ne 'local' -or $lark.command[0] -ne 'cmd.exe' -or $lark.command.Count -lt 4) { throw 'opencode: local command array wrong' }
    if ($oc.mcp.huggingface.type -ne 'remote') { throw 'opencode: remote shape wrong' }
    Write-Host 'PASS opencode local/remote shapes'

    # 4) workbuddy / vscode 键名
    $wb = Read-J (Join-Path $fakeHome '.workbuddy\mcp.json')
    if (-not $wb.mcpServers.huggingface) { throw 'workbuddy merge failed' }
    $vs = Read-J (Join-Path $fakeHome 'AppData\Roaming\Code\User\mcp.json')
    if (-not $vs.servers.'lark-mcp') { throw 'vscode servers key failed' }
    Write-Host 'PASS workbuddy + vscode key names'

    # 5) codex：既有段不动、新增托管段、bearer_token_env_var 间接引用、sse 跳过
    $codexToml = [IO.File]::ReadAllText((Join-Path $fakeHome '.codex\config.toml'))
    if ($codexToml -notmatch "command = 'USER-OWN-VALUE'") { throw 'codex: existing section touched' }
    if ($codexToml -notmatch '\[mcp_servers\.huggingface\]') { throw 'codex: huggingface not appended' }
    if ($codexToml -notmatch 'bearer_token_env_var') { throw 'codex: bearer indirection missing' }
    if ($codexToml -match 'BAIDU_PAN') { throw 'codex: sse server should be skipped' }
    Write-Host 'PASS codex managed sections (existing untouched + bearer env + sse skip)'

    # 6) codex 幂等：二跑零新增、托管标记不重复
    $stampCount = ([regex]::Matches($codexToml, [regex]::Escape('agent-sync managed'))).Count
    & (Join-Path $repo 'setup-mcp.ps1') -Targets codex -HomeDir $fakeHome 2>&1 | Out-Null
    $codexToml2 = [IO.File]::ReadAllText((Join-Path $fakeHome '.codex\config.toml'))
    if (([regex]::Matches($codexToml2, [regex]::Escape('agent-sync managed'))).Count -ne $stampCount) { throw 'codex rerun duplicated managed block' }
    if ($codexToml2 -ne $codexToml) { throw 'codex rerun modified the file' }
    Write-Host 'PASS codex rerun idempotent'

    # 7) generated 产物（claude/kimi）
    foreach ($g in @('claude.mcp.json', 'kimi.mcp.json')) {
        if (-not (Test-Path (Join-Path $repo "mcp\generated\$g"))) { throw "generated $g missing" }
    }
    Write-Host 'PASS generated claude/kimi artifacts'
}
finally {
    $env:APPDATA = $prevAppData
    if ($prevPat) { $env:GITHUB_MCP_PAT = $prevPat }
    if ($prevToken) { $env:BAIDU_PAN_MCP_TOKEN = $prevToken }
}

Write-Host 'ALL_SETUP_MCP_TESTS_PASS'
