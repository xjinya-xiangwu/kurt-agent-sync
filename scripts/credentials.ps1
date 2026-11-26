# scripts/credentials.ps1 — M-S3: sync.ps1 open / doctor 的实现（sync-credentials-spec §5/§6）。
# 纪律（spec §9.3，任何执行者同样适用）：不回显解密值、不把值写入 memory/日志/commit message/剪贴板；
#   校验请求只发往 secrets-map 白名单域（下方常量，CLI 参数不可注入）；本文件所有输出只含 id/状态/字节数。
# 前置关系：age 加密链（keygen/seal/rotate-key）属 M-S2，未初始化时 open/doctor 以明确状态优雅降级
#   （no-ciphertext / no-age 不是崩溃，是待初始化信号）。

$script:CredAllowedHosts = @('api.github.com', 'pan.baidu.com', 'api.notion.com', 'open.feishu.cn')

function Get-CredMap([string]$Repo) {
    $path = Join-Path $Repo 'credentials\secrets-map.json'
    if (-not (Test-Path $path)) { throw 'CRED_MAP_MISSING: credentials/secrets-map.json 不存在' }
    # .NET ReadAllText 默认 UTF8（无 BOM 也正确）；PS5.1 Get-Content 无 -Encoding 时按 ANSI/GBK 读会毁中文
    $raw = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    $o = [PSCustomObject]@{}
    foreach ($p in $raw.PSObject.Properties) {
        if ($p.Name.StartsWith('$')) { continue }   # '$schema-note' 等元数据键不是凭证
        $o | Add-Member -MemberType NoteProperty -Name $p.Name -Value $p.Value
    }
    return $o
}

# inventory.md 表格 → @{ <enc stem> = @{ expires=..; rotated=.. } }（解析失败容忍：doctor L4 报 WARN 不崩）
function Get-CredInventory([string]$Repo) {
    $inv = @{}
    $path = Join-Path $Repo 'credentials\inventory.md'
    if (-not (Test-Path $path)) { return $inv }
    foreach ($ln in [IO.File]::ReadAllLines($path)) {
        if ($ln -notmatch '^\s*\|') { continue }
        $cells = @($ln -split '\|' | ForEach-Object { $_.Trim() })
        if ($cells.Count -lt 6 -or $cells[1] -eq '' -or $cells[1] -eq 'id') { continue }
        if ($cells[1] -eq '--') { continue }
        $inv[$cells[3] -replace '\.enc$', ''] = @{ expires = $cells[4]; rotated = $cells[5] }
    }
    return $inv
}

function Resolve-AgeBin([string]$Repo) {
    $cand = $env:AGE_BIN
    if ($cand -and (Test-Path $cand)) { return $cand }
    $cand = Join-Path $Repo 'credentials\bin\age.exe'
    if (Test-Path $cand) { return $cand }
    $cmd = Get-Command age -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

# 私钥落盘分级（spec §3.4）：AGE_PRIVATE_KEY_FILE 显式指定，或 B 级 ~/.age/key.txt；A 级（密码管理器临时释放）由使用方先放到前者
function Resolve-AgeKey {
    $cand = $env:AGE_PRIVATE_KEY_FILE
    if ($cand -and (Test-Path $cand)) { return $cand }
    $cand = Join-Path $HOME '.age\key.txt'
    if (Test-Path $cand) { return $cand }
    return $null
}

function ConvertFrom-Dotenv([string]$text) {
    $o = @{}
    foreach ($ln in ($text -split "\r?\n")) {
        $t = $ln.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $i = $t.IndexOf('=')
        if ($i -lt 1) { continue }
        $o[$t.Substring(0, $i).Trim()] = $t.Substring($i + 1).Trim()
    }
    return $o
}

function Backup-CredFile([string]$path, [string]$agent) {
    if (-not (Test-Path $path)) { return $null }
    $bdir = Join-Path (Split-Path -Parent $path) '_backup'
    New-Item -ItemType Directory -Force -Path $bdir | Out-Null
    $dst = Join-Path $bdir ("{0}-{1}.{2}.bak" -f $agent, (Split-Path -Leaf $path), (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Copy-Item $path $dst
    return $dst
}

function Get-JsonPath($obj, [string]$path) {
    $cur = $obj
    foreach ($seg in ($path -split '\.')) {
        if ($null -eq $cur) { return $null }
        if ($cur -is [System.Management.Automation.PSCustomObject]) {
            $p = $cur.PSObject.Properties[$seg]
            if (-not $p) { return $null }
            $cur = $p.Value
        }
        elseif ($cur -is [System.Collections.IEnumerable] -and $cur -isnot [string]) {
            $idx = 0
            if (-not [int]::TryParse($seg, [ref]$idx)) { return $null }
            $arr = @($cur)
            if ($idx -ge $arr.Count) { return $null }
            $cur = $arr[$idx]
        }
        else { return $null }
    }
    return $cur
}

# L3 端点握手：url/headers 来自入库的 secrets-map（白名单域常量校验），{value} 只在内存拼接
function Invoke-CredEndpoint($validate, [string]$value) {
    $req = $validate.request
    $url = $req.url -replace '\{value-urlenc\}', ([uri]::EscapeDataString($value)) -replace '\{value\}', $value
    $hostName = ([uri]$url).Host
    if ($script:CredAllowedHosts -notcontains $hostName) { return @{ status = 'FAIL'; detail = "host '$hostName' 不在白名单（secrets-map 被改动？）" } }
    $hdrs = @{}
    if ($req.headers) { foreach ($p in $req.headers.PSObject.Properties) { $hdrs[$p.Name] = ($p.Value -replace '\{value\}', $value) } }
    try {
        $r = Invoke-WebRequest -Uri $url -Method $req.method -Headers $hdrs -UseBasicParsing -TimeoutSec 15
        $code = [int]$r.StatusCode; $body = $r.Content
    } catch {
        $code = $null
        $resp = $_.Exception.Response
        if ($resp) { $code = [int]$resp.StatusCode }
        if ($null -eq $code) { return @{ status = 'FAIL'; detail = '网络不可达/超时' } }
    }
    $pass = $validate.pass
    if ($code -ne [int]$pass.http) { return @{ status = 'FAIL'; detail = "HTTP $code（期望 $($pass.http)）——token 失效则走 recovery" } }
    if ($pass.json_path) {
        try { $j = $body | ConvertFrom-Json } catch { return @{ status = 'FAIL'; detail = "HTTP 200 但响应非 JSON" } }
        $got = Get-JsonPath $j $pass.json_path
        if ($null -eq $got) { return @{ status = 'FAIL'; detail = "json_path '$($pass.json_path)' 为空" } }
        if ($pass.PSObject.Properties['json_equals']) {
            if ("$got" -ne "$($pass.json_equals)") { return @{ status = 'FAIL'; detail = "json_path 值不匹配（got=$got）" } }
        }
    }
    return @{ status = 'PASS'; detail = "HTTP $code" }
}

# L4 时效：map.expires '30d-from-seal' + inventory.last_rotated；<7d WARN，过期 FAIL（spec §8.2 节奏）
function Get-CredFreshness($expires, $invRow) {
    if (-not $expires -or $expires -eq '长期') { return @{ status = 'PASS'; detail = '长期' } }
    if ($expires -notmatch '(\d+)d') { return @{ status = 'WARN'; detail = "expires='$expires' 无法解析" } }
    $days = [int]$Matches[1]
    $rot = $null
    if ($invRow -and $invRow.rotated -match '(\d{4}-\d{2}-\d{2})') { $rot = [datetime]$Matches[1] }
    if (-not $rot) { return @{ status = 'WARN'; detail = "无 last_rotated（先 seal 记台账）；周期 ${days}d" } }
    $left = ($rot.AddDays($days) - (Get-Date)).Days
    if ($left -lt 0) { return @{ status = 'FAIL'; detail = "已过期 $(-$left)d（周期 ${days}d）——走 recovery 重扫再 seal" } }
    if ($left -lt 7) { return @{ status = 'WARN'; detail = "剩 ${left}d——按 §8.2 提前轮换" } }
    return @{ status = 'PASS'; detail = "剩 ${left}d（周期 ${days}d）" }
}

# §6 填充算法（单目标）：只替换字面占位符；写前必备份；无变化不写；幂等。返回 filled/already/no-placeholder
function Invoke-CredFill([string]$TargetPath, [string[]]$Placeholders, [string]$Value, [string]$Agent) {
    if (-not (Test-Path $TargetPath)) { return 'no-target' }
    $text = [IO.File]::ReadAllText($TargetPath)
    $newText = $text
    foreach ($ph in $Placeholders) { $newText = $newText.Replace($ph, $Value) }
    if ($newText -eq $text) {
        if ($text.Contains($Value)) { return 'already' }
        return 'no-placeholder'   # 该端无占位符——先跑 asp install 部署结构，或值已手填为其它形态
    }
    $bak = Backup-CredFile $TargetPath $Agent
    [IO.File]::WriteAllText($TargetPath, $newText)   # .NET 默认 UTF8 无 BOM（spec §11 PS5.1 BOM 坑）
    return "filled（备份 $bak）"
}

function Invoke-CredOpen {
    # spec §5 open：pull → sha256 校验 → 解密到 %TEMP% → 占位符填充（§6 算法）→ 清理 → 报告
    param([string]$Repo, [string]$CredAgent, [string]$Only, [switch]$SkipPull)
    $credDir = Join-Path $Repo 'credentials'
    $map = Get-CredMap $Repo

    if (-not $SkipPull) {
        $pullOut = @(git -C $Repo pull --ff-only 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "OPEN_PULL_FAILED: git pull --ff-only 失败（spec §8.3：宁可不填，不填旧密文）；可用 -SkipPull 跳过。输出：$($pullOut -join ' ')" }
    }

    $onlySet = $null
    if ($Only) { $onlySet = @($Only -split ',' | ForEach-Object { $_.Trim().ToLowerInvariant() }) }

    $ageBin = Resolve-AgeBin $Repo
    $ageKey = Resolve-AgeKey
    $tmp = Join-Path $env:TEMP ('cred-open-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $hardFail = 0

    try {
        foreach ($p in $map.PSObject.Properties) {
            $keyName = $p.Name; $def = $p.Value
            $stem = ([IO.Path]::GetFileNameWithoutExtension($def.enc))
            if ($onlySet -and -not ($onlySet -contains $keyName.ToLowerInvariant() -or $onlySet -contains $stem.ToLowerInvariant())) { continue }
            Write-Host "[open] $keyName"
            $encPath = Join-Path $credDir $def.enc
            if (-not (Test-Path $encPath)) { Write-Host '  (all agents): no-ciphertext —— 该凭证尚未 seal（M-S2 链路未初始化）'; continue }

            # L1 前置：sha256 完整性
            $sidecar = "$encPath.sha256"
            $wantHash = $null
            if (Test-Path $sidecar) { $wantHash = ([IO.File]::ReadAllLines($sidecar)[0] -split '\s+')[0] }
            $gotHash = (Get-FileHash $encPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($wantHash -and $gotHash -ne $wantHash.ToLowerInvariant()) {
                Write-Host '  (all agents): FAIL sha256 不匹配——密文损坏或被替换，拒填'; $hardFail++; continue
            }
            if (-not $ageBin -or -not $ageKey) {
                Write-Host '  (all agents): FAIL 缺 age 二进制或本机私钥（spec §3.4：私钥经一次性渠道带入 ~/.age/key.txt 或设 AGE_PRIVATE_KEY_FILE）'
                $hardFail++; continue
            }
            $decPath = Join-Path $tmp "$stem.dec"
            # 2>&1 在 EAP=Stop 下会把 age 的 stderr 变 terminating error（sync.ps1 Invoke-RebaseOrFail 同款护栏）
            $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
            try { $ageOut = @(& $ageBin --decrypt -i $ageKey -o $decPath $encPath 2>&1 | ForEach-Object { "$_" }) }
            finally { $ErrorActionPreference = $prevEap }
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path $decPath)) { Write-Host '  (all agents): FAIL age 解密失败（私钥不在收件人集？）'; $hardFail++; continue }
            $values = ConvertFrom-Dotenv ([IO.File]::ReadAllText($decPath))
            $value = $values[$keyName]
            if (-not $value) { Write-Host "  (all agents): FAIL 解密文件中无 $keyName 键"; $hardFail++; continue }

            foreach ($t in $def.targets) {
                if ($CredAgent -and $t.agent -ne $CredAgent) { continue }
                $tPath = $t.file -replace '^~/', "$HOME/" -replace '^~\\', "$HOME\"
                if (-not (Test-Path $tPath)) { Write-Host ("  {0,-10}: no-target（该端未装/未部署）" -f $t.agent); continue }
                $status = Invoke-CredFill -TargetPath $tPath -Placeholders @($t.placeholders) -Value $value -Agent $t.agent
                Write-Host ("  {0,-10}: {1}" -f $t.agent, $status)
            }
        }
    }
    finally {
        # §9.2：异常路径也清理；PS5.1 无 shred，先覆写随机再删
        if (Test-Path $tmp) {
            Get-ChildItem $tmp -File | ForEach-Object { [IO.File]::WriteAllText($_.FullName, [guid]::NewGuid().ToString('N') * 8) }
            Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    if ($hardFail -gt 0) { Write-Host "[open] 完成，$hardFail 项硬失败"; return 1 }
    Write-Host '[open] 完成'
    return 0
}

function Invoke-CredDoctor {
    # spec §5 doctor：L1 密文 / L2 落位 / L3 端点 / L4 时效；FAIL → 退出码 1
    param([string]$Repo, [switch]$All, [switch]$JsonOut)
    $credDir = Join-Path $Repo 'credentials'
    $map = Get-CredMap $Repo
    $inv = Get-CredInventory $Repo
    $ageBin = Resolve-AgeBin $Repo
    $ageKey = Resolve-AgeKey
    $tmp = Join-Path $env:TEMP ('cred-doctor-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $rows = @()
    $nFail = 0; $nWarn = 0

    try {
        foreach ($p in $map.PSObject.Properties) {
            $keyName = $p.Name; $def = $p.Value
            $stem = ([IO.Path]::GetFileNameWithoutExtension($def.enc))
            $encPath = Join-Path $credDir $def.enc
            $invRow = if ($inv.ContainsKey($stem)) { $inv[$stem] } else { $null }

            # L1 密文
            if (-not (Test-Path $encPath)) {
                $l1 = @{ status = 'SKIP'; detail = '无 .enc（未 seal，M-S2 待初始化）' }
                $value = $null
            } else {
                $sidecar = "$encPath.sha256"
                $sha = 'PASS'
                if (Test-Path $sidecar) {
                    $wantHash = ([IO.File]::ReadAllLines($sidecar)[0] -split '\s+')[0]
                    if ((Get-FileHash $encPath -Algorithm SHA256).Hash.ToLowerInvariant() -ne $wantHash.ToLowerInvariant()) { $sha = 'FAIL sha256 不匹配' }
                } else { $sha = 'WARN 无 .sha256 sidecar' }
                if ($sha -eq 'PASS' -and $ageBin -and $ageKey) {
                    $decPath = Join-Path $tmp "$stem.dec"
                    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
                    try { $null = @(& $ageBin --decrypt -i $ageKey -o $decPath $encPath 2>&1 | ForEach-Object { "$_" }) }
                    finally { $ErrorActionPreference = $prevEap }
                    if ($LASTEXITCODE -eq 0 -and (Test-Path $decPath)) {
                        $values = ConvertFrom-Dotenv ([IO.File]::ReadAllText($decPath))
                        $value = $values[$keyName]
                        $l1 = @{ status = 'PASS'; detail = 'sha256 一致 + 可解密' }
                    } else { $value = $null; $l1 = @{ status = 'FAIL'; detail = 'age 解密失败（私钥不在收件人集？）' } }
                } elseif ($sha -ne 'PASS') { $value = $null; $l1 = @{ status = 'FAIL'; detail = $sha } }
                else { $value = $null; $l1 = @{ status = 'WARN'; detail = '密文在，但本机缺 age/私钥，无法验证可解' } }
            }
            if ($l1.status -eq 'FAIL') { $nFail++ } elseif ($l1.status -eq 'WARN') { $nWarn++ }

            # L2 落位
            $l2 = @()
            $hasTarget = $false
            foreach ($t in $def.targets) {
                $tPath = $t.file -replace '^~/', "$HOME/" -replace '^~\\', "$HOME\"
                if (-not (Test-Path $tPath)) { $l2 += ("{0}=no-target" -f $t.agent); continue }
                $hasTarget = $true
                $text = [IO.File]::ReadAllText($tPath)
                $phPresent = $false
                foreach ($ph in $t.placeholders) { if ($text.Contains($ph)) { $phPresent = $true; break } }
                if ($phPresent) { $l2 += ("{0}=not-filled" -f $t.agent) }
                elseif ($value -and $text.Contains($value)) { $l2 += ("{0}=filled" -f $t.agent) }
                elseif ($value) { $l2 += ("{0}=no-placeholder" -f $t.agent) }
                else { $l2 += ("{0}=filled-or-absent（无明文值无法区分）" -f $t.agent) }
            }
            if (-not $All -and -not $hasTarget -and $l1.status -eq 'SKIP') {
                # 该机无任何落位目标且无密文——默认收起为一句 skip，-All 展开全部
                $l2 = @('no-target on this machine')
            }

            # L3 端点（仅持明文值时；域名白名单在 Invoke-CredEndpoint 内强制）
            if ($value) { $l3 = Invoke-CredEndpoint $def.validate $value }
            else { $l3 = @{ status = 'SKIP'; detail = '未取得明文值（未 seal / 无法解密）' } }
            if ($l3.status -eq 'FAIL') { $nFail++ } elseif ($l3.status -eq 'WARN') { $nWarn++ }

            # L4 时效
            $l4 = Get-CredFreshness $def.expires $invRow
            if ($l4.status -eq 'FAIL') { $nFail++ } elseif ($l4.status -eq 'WARN') { $nWarn++ }

            $rows += [ordered]@{
                id = $keyName
                L1_cipher   = $l1.status; L1_detail   = $l1.detail
                L2_targets  = ($l2 -join ', ')
                L3_endpoint = $l3.status; L3_detail   = $l3.detail
                L4_freshness = $l4.status; L4_detail  = $l4.detail
            }
        }
    }
    finally {
        if (Test-Path $tmp) {
            Get-ChildItem $tmp -File -ErrorAction SilentlyContinue | ForEach-Object { [IO.File]::WriteAllText($_.FullName, [guid]::NewGuid().ToString('N') * 8) }
            Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if ($JsonOut) {
        [IO.File]::WriteAllText("$env:TEMP\cred-doctor-out.json", (($rows | ConvertTo-Json -Depth 4) + "`n"))
        [IO.File]::ReadAllText("$env:TEMP\cred-doctor-out.json")
        Remove-Item "$env:TEMP\cred-doctor-out.json" -Force
    }
    else {
        foreach ($r in $rows) {
            Write-Host ("{0}:" -f $r.id)
            Write-Host ("  L1 密文 : {0}  {1}" -f $r.L1_cipher, $r.L1_detail)
            Write-Host ("  L2 落位 : {0}" -f $r.L2_targets)
            Write-Host ("  L3 端点 : {0}  {1}" -f $r.L3_endpoint, $r.L3_detail)
            Write-Host ("  L4 时效 : {0}  {1}" -f $r.L4_freshness, $r.L4_detail)
        }
    }
    $summary = "DOCTOR RESULT: fail=$nFail warn=$nWarn total=$($rows.Count)"
    if ($JsonOut) { Write-Host $summary } else { Write-Host $summary }
    if ($nFail -gt 0) { return 1 }
    return 0
}
