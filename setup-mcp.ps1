# Generate per-agent MCP configs from mcp/mcp-servers.json (canonical registry).
# Usage: .\setup-mcp.ps1 [-Targets cursor,vscode,opencode,claude,zcode,codex,workbuddy,kimi] [-IncludeOptional]
# M-S3 (sync-plane-design §4)：8 端一条命令拉齐。默认全部 8 端。
#   cursor    ~/.cursor/mcp.json              {"mcpServers": ...}（CC 同构，typed）
#   vscode    %APPDATA%\Code\User\mcp.json    {"servers": ...}
#   opencode  ~/.config/opencode/opencode.json {"mcp": {...}}（local=command 数组 / remote）
#   claude    mcp/generated/claude.mcp.json（gitignored）+ 注册提示
#   zcode     ~/.zcode/cli/config.json        {"mcp":{"servers": ...}}（嵌套两层）
#   codex     ~/.codex/config.toml            [mcp_servers.<name>] 托管段追加（既有段不动）
#   workbuddy ~/.workbuddy/mcp.json           {"mcpServers": ...}（与 cursor 同构）
#   kimi      mcp/generated/kimi.mcp.json（CC 格式通用件；放项目根 .kimi/mcp.json 或设置界面粘贴）
# claude target: writes mcp/generated/claude.mcp.json AND lists the server keys.
#   Real tokens: set env GITHUB_MCP_PAT / BAIDU_PAN_MCP_TOKEN before running, or fill generated files locally.
#   Security (2026-10-05 audit): expanded JSON may contain real tokens - it is ONLY written to the
#   gitignored generated file; never echo it to terminals/logs (the old per-server add-json echo removed).
param(
    [string[]]$Targets = @('cursor', 'vscode', 'opencode', 'claude', 'zcode', 'codex', 'workbuddy', 'kimi'),
    [switch]$IncludeOptional,
    # 用户目录重定向（默认本机 HOME；测试用假 home 隔离，勿指向仓库内）
    [string]$HomeDir = $HOME
)
$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent $MyInvocation.MyCommand.Path
$registry = [IO.File]::ReadAllText((Join-Path $Repo 'mcp\mcp-servers.json')) | ConvertFrom-Json
$GenDir = Join-Path $Repo 'mcp\generated'
New-Item -ItemType Directory -Force -Path $GenDir | Out-Null

# expand placeholders; tokens resolve from env if set, else stay literal
function Expand-Templates([object]$node) {
    if ($node -is [System.Management.Automation.PSCustomObject]) {
        $o = [ordered]@{}
        foreach ($p in $node.PSObject.Properties) { $o[$p.Name] = Expand-Templates $p.Value }
        return $o
    }
    if ($node -is [array]) { return ,@($node | ForEach-Object { Expand-Templates $_ }) }
    if ($node -is [string]) {
        $s = $node -replace '\$\{HOME\}', $HomeDir
        foreach ($t in @('GITHUB_MCP_PAT', 'BAIDU_PAN_MCP_TOKEN')) {
            $v = [Environment]::GetEnvironmentVariable($t)
            if ($v) { $s = $s -replace ("\$\{" + $t + "\}"), $v }
        }
        return $s
    }
    return $node
}

$sel = @{}
foreach ($p in $registry.servers.PSObject.Properties) {
    if ($p.Value.optional -and -not $IncludeOptional) { continue }
    if ($p.Value.platforms -and $p.Value.platforms -notcontains 'windows') { continue }
    $sel[$p.Name] = Expand-Templates $p.Value
}
Write-Host "servers included: $($sel.Keys -join ', ')"

# CC/ZCode-style typed def -> {type, command/args 或 url/headers, timeout}
function To-Typed($s) {
    $o = [ordered]@{ type = $s.transport; }
    if ($s.transport -eq 'stdio') { $o.command = $s.command; $o.args = $s.args }
    else { $o.url = $s.url; if ($s.headers) { $o.headers = $s.headers } }
    if ($s.timeoutMs) { $o.timeout = $s.timeoutMs }
    return $o
}

# 写前备份：<dir>\_backup\<agent>-<basename>.<ts>.bak（与 sync.ps1 open 的 spec §6 约定一致）
function Backup-File([string]$path, [string]$agent) {
    if (-not (Test-Path $path)) { return }
    $bdir = Join-Path (Split-Path -Parent $path) '_backup'
    New-Item -ItemType Directory -Force -Path $bdir | Out-Null
    Copy-Item $path (Join-Path $bdir ("{0}-{1}.{2}.bak" -f $agent, (Split-Path -Leaf $path), (Get-Date -Format 'yyyyMMdd-HHmmss')))
}

# 结构统计（JSON 往返守卫用）：重序列化后 arrays/objects/leaves 任一减少即视为损坏（如 PS5.1 空数组/单元
# 素数组的折叠坑），拒绝写盘。只增不覆盖的合并语义下，统计只可能不减。
function Get-JsonStats($node, $stats) {
    if ($null -eq $node) { $stats.leaves++; return }
    if ($node -is [System.Management.Automation.PSCustomObject]) {
        $stats.objects++
        foreach ($p in $node.PSObject.Properties) { Get-JsonStats $p.Value $stats }
        return
    }
    if ($node -is [System.Collections.IEnumerable] -and $node -isnot [string] -and $node -isnot [char]) {
        $stats.arrays++
        foreach ($e in @($node)) { Get-JsonStats $e $stats }
        return
    }
    $stats.leaves++
}

function Merge-JsonFile([string]$path, [string[]]$keyPath, [scriptblock]$buildValue, [string]$agent) {
    # R6：JSONC 兼容（VS Code mcp.json 允许注释）——剥行/块注释后再解析；解析失败跳过不写，绝不截断用户配置
    $raw = if (Test-Path $path) { [IO.File]::ReadAllText($path) } else { $null }
    $origStats = @{ objects = 0; arrays = 0; leaves = 0 }
    $json = $null
    if ($raw) {
        try {
            $clean = $raw -replace '(?s)/\*.*?\*/', '' -replace '(?m)^\s*//.*$', ''
            $json = $clean | ConvertFrom-Json
            Get-JsonStats $json $origStats
        }
        catch { Write-Host "  $path : 解析失败（跳过，不写）——$_"; return }
    }
    if (-not $json) { $json = [PSCustomObject]@{} }

    # 逐级下钻/创建中间对象（keyPath 形如 @('mcp','servers')）
    $cursor = $json
    for ($i = 0; $i -lt $keyPath.Count - 1; $i++) {
        $k = $keyPath[$i]
        $prop = $cursor.PSObject.Properties[$k]
        if (-not $prop -or $prop.Value -isnot [System.Management.Automation.PSCustomObject]) {
            if ($prop) { $prop.Value = [PSCustomObject]@{} } else { $cursor | Add-Member -Force -MemberType NoteProperty -Name $k -Value ([PSCustomObject]@{}) }
        }
        $cursor = $cursor.PSObject.Properties[$k].Value
    }
    $leaf = $keyPath[-1]

    if ($cursor.PSObject.Properties[$leaf]) { Write-Host "  $path : '$($keyPath -join '.')' already has entries, merging (existing keys win)" }
    # 必须用 [ordered]：无序 @{} 的枚举序随进程随机化（.NET 字符串哈希随机化），会导致每次跑都判"有变化"而重写
    $bucket = [ordered]@{}
    $leafProp = $cursor.PSObject.Properties[$leaf]
    if ($leafProp) { foreach ($p in $leafProp.Value.PSObject.Properties) { $bucket[$p.Name] = $p.Value } }
    foreach ($k in $sel.Keys) { if (-not $bucket.Contains($k)) { $bucket[$k] = & $buildValue $sel[$k] } }
    if ($leafProp) { $leafProp.Value = [PSCustomObject]$bucket } else { $cursor | Add-Member -Force -MemberType NoteProperty -Name $leaf -Value ([PSCustomObject]$bucket) }

    $out = $json | ConvertTo-Json -Depth 100
    if ($raw -ceq $out) { Write-Host "  $path : unchanged, skip write"; return }
    # 往返守卫：重序列化不得丢失任何结构（M-S3 新增；zcode 等大配置全量重写前的最后防线）
    $newStats = @{ objects = 0; arrays = 0; leaves = 0 }
    try { Get-JsonStats (($out | ConvertFrom-Json)) $newStats } catch { Write-Host "  $path : 回读失败（拒绝写盘）——$_"; return }
    if ($newStats.arrays -lt $origStats.arrays -or $newStats.objects -lt $origStats.objects -or $newStats.leaves -lt $origStats.leaves) {
        Write-Host "  $path : 往返守卫命中（重序列化丢结构 objects $($origStats.objects)->$($newStats.objects) arrays $($origStats.arrays)->$($newStats.arrays)），拒绝写盘"
        return
    }
    # R6：原子写（临时文件 + rename）+ 写前备份——这些文件可能含用户既有 token，崩溃不得截断
    Backup-File $path $agent
    $tmp = "$path.asp-tmp"
    [IO.File]::WriteAllText($tmp, $out)
    Move-Item -Force $tmp $path
    Write-Host "  wrote $path"
}

# headers 取值兼容两种形态：PSCustomObject（解析 JSON 直出）与 OrderedDictionary（Expand-Templates 产物）。
# 坑：OrderedDictionary 的 PSObject.Properties['name'] 索引返回 null，须用键索引。
function Get-Header([object]$headers, [string]$name) {
    if ($null -eq $headers) { return $null }
    if ($headers -is [System.Collections.IDictionary]) { return $headers[$name] }
    $p = $headers.PSObject.Properties[$name]
    if ($p) { return $p.Value }
    return $null
}

# codex（TOML）：把 stdio/http 型 server 翻译成 [mcp_servers.<name>] 段，文本级托管追加。
# 既有段一律不动（existing keys win）；sse 型跳过（Codex 兼容性未验证，不往活配置写可疑结构）。
# token 不落值：headers 里的 Bearer ${VAR} 翻译成 bearer_token_env_var（值走环境变量，与模板一致）。
function To-TomlStr([string]$v) { "'" + ($v -replace "'", "''") + "'" }

function ConvertTo-CodexTomlBlock([string]$name, $s) {
    if ($s.transport -eq 'sse') { Write-Host "  codex: skip '$name' (sse 型，Codex 兼容性未验证)"; return $null }
    $L = New-Object System.Collections.Generic.List[string]
    $L.Add("[mcp_servers.$name]")
    if ($s.transport -eq 'stdio') {
        $L.Add('command = ' + (To-TomlStr $s.command))
        $L.Add('args = [' + ((@($s.args) | ForEach-Object { To-TomlStr $_ }) -join ', ') + ']')
    }
    else {
        $L.Add('url = ' + (To-TomlStr $s.url))
        $envName = $null
        if ($s.headers) {
            $auth = Get-Header $s.headers 'Authorization'
            if (($auth -is [string]) -and $auth -match '^\s*Bearer\s+\$\{([A-Za-z0-9_]+)\}\s*$') { $envName = $Matches[1] }
        }
        if ($envName) { $L.Add('bearer_token_env_var = ' + (To-TomlStr $envName)) }
        elseif ($s.headers) { Write-Host "  codex: skip '$name' (非 Bearer 占位符的 headers 无法映射为 env 间接引用)"; return $null }
    }
    return ($L -join "`r`n")
}

function Merge-CodexToml([string]$path) {
    $text = if (Test-Path $path) { [IO.File]::ReadAllText($path) } else { '' }
    $existing = @{}
    foreach ($m in [regex]::Matches($text, '(?m)^\s*\[mcp_servers\.(?:"([^"]+)"|([A-Za-z0-9_-]+))\]\s*$')) {
        $n = if ($m.Groups[1].Value) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        $existing[$n.ToLowerInvariant()] = $true
    }
    $blocks = @()
    foreach ($k in $sel.Keys) {
        if ($existing.ContainsKey($k.ToLowerInvariant())) { continue }
        $b = ConvertTo-CodexTomlBlock $k $sel[$k]
        if ($b) { $blocks += $b }
    }
    if ($blocks.Count -eq 0) { Write-Host "  $path : nothing to add"; return }
    Backup-File $path 'codex'
    $stamp = Get-Date -Format 'yyyy-MM-dd'
    $newText = $text.TrimEnd() + "`r`n`r`n# --- agent-sync managed (setup-mcp $stamp) ---`r`n" + ($blocks -join "`r`n`r`n") + "`r`n"
    $tmp = "$path.asp-tmp"
    [IO.File]::WriteAllText($tmp, $newText)
    Move-Item -Force $tmp $path
    Write-Host "  wrote $path (appended $($blocks.Count) managed section(s))"
}

foreach ($t in $Targets) {
    switch ($t) {
        'cursor' {
            $dir = Join-Path $HomeDir '.cursor'; New-Item -ItemType Directory -Force -Path $dir | Out-Null
            Merge-JsonFile (Join-Path $dir 'mcp.json') @('mcpServers') { param($s) To-Typed $s } 'cursor'
        }
        'vscode' {
            $path = Join-Path $env:APPDATA 'Code\User\mcp.json'
            New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
            Merge-JsonFile $path @('servers') { param($s) To-Typed $s } 'vscode'
        }
        'opencode' {
            $dir = Join-Path $HomeDir '.config\opencode'; New-Item -ItemType Directory -Force -Path $dir | Out-Null
            # opencode: local -> command array; remote/sse -> {type,url,headers}
            Merge-JsonFile (Join-Path $dir 'opencode.json') @('mcp') {
                param($s)
                if ($s.transport -eq 'stdio') {
                    $cmd = @($s.command) + @($s.args)
                    [ordered]@{ type = 'local'; command = $cmd; enabled = $true }
                } else {
                    $o = [ordered]@{ type = 'remote'; url = $s.url; enabled = $true }
                    if ($s.headers) { $o.headers = $s.headers }
                    $o
                }
            } 'opencode'
        }
        'claude' {
            $servers = [ordered]@{}
            foreach ($k in $sel.Keys) { $servers[$k] = To-Typed $sel[$k] }
            $proj = [ordered]@{ mcpServers = $servers }
            $genPath = Join-Path $GenDir 'claude.mcp.json'
            [IO.File]::WriteAllText($genPath, ($proj | ConvertTo-Json -Depth 100))
            Write-Host "  wrote $genPath (gitignored)"
            Write-Host "  register user-scope with: claude mcp add-json <server> '<json>' -s user"
            Write-Host "    servers: $($sel.Keys -join ', ')"
            Write-Host "  NOTE: expanded JSON may contain real tokens - it lives only in the gitignored generated file; do not echo it to terminals/logs."
        }
        'zcode' {
            $path = Join-Path $HomeDir '.zcode\cli\config.json'
            New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
            Merge-JsonFile $path @('mcp', 'servers') { param($s) To-Typed $s } 'zcode'
        }
        'codex' {
            Merge-CodexToml (Join-Path $HomeDir '.codex\config.toml')
        }
        'workbuddy' {
            $dir = Join-Path $HomeDir '.workbuddy'; New-Item -ItemType Directory -Force -Path $dir | Out-Null
            Merge-JsonFile (Join-Path $dir 'mcp.json') @('mcpServers') { param($s) To-Typed $s } 'workbuddy'
        }
        'kimi' {
            # Kimi CLI/Kimiwork：CC 格式通用件（FORMATS.md「Kimi CLI」行）；与 claude 同为 generated 产物，不猜活配置路径
            $servers = [ordered]@{}
            foreach ($k in $sel.Keys) { $servers[$k] = To-Typed $sel[$k] }
            $proj = [ordered]@{ mcpServers = $servers }
            $genPath = Join-Path $GenDir 'kimi.mcp.json'
            [IO.File]::WriteAllText($genPath, ($proj | ConvertTo-Json -Depth 100))
            Write-Host "  wrote $genPath (gitignored)"
            Write-Host "  use: copy to project root .kimi/mcp.json, or paste entries in Kimi settings UI"
        }
        default { Write-Host "  unknown target '$t' (supported: cursor, vscode, opencode, claude, zcode, codex, workbuddy, kimi)" }
    }
}
Write-Host "`nNOTE: if env tokens were set, generated/user files now contain real tokens - they live outside the repo or under mcp/generated/ (gitignored). Never move them into the repo."
