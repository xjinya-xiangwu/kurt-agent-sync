# Render safe templates to a gitignored review directory. NEVER applies to an active agent config.
param([string]$OutputDirectory = '', [string]$TargetHome = $HOME)
$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $Repo 'mcp\generated\environment' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$RepoPath = [IO.Path]::GetFullPath($Repo).TrimEnd('\')
$Allowed = [IO.Path]::GetFullPath((Join-Path $Repo 'mcp\generated')).TrimEnd('\') + '\'
if ($OutputDirectory.StartsWith($RepoPath + '\', [StringComparison]::OrdinalIgnoreCase) -and -not $OutputDirectory.StartsWith($Allowed, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Output inside repository must be under gitignored mcp/generated'
}
$ActiveCodex = [IO.Path]::GetFullPath(([IO.Path]::Combine($TargetHome, '.codex'))).TrimEnd('\')
if ($OutputDirectory.TrimEnd('\') -eq $ActiveCodex -or $OutputDirectory.StartsWith($ActiveCodex + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Refusing to render directly into a live Codex directory'
}
$batch = @{}
foreach ($name in @('config.toml.template', 'hooks.json')) {
    $text = Get-Content -LiteralPath (Join-Path $Repo "codex\$name") -Raw -Encoding UTF8
    $text = [regex]::Replace($text, '\$\{([A-Z0-9_]+)\}', {
        param($match)
        $key = $match.Groups[1].Value
        $value = if ($key -eq 'HOME') { $TargetHome } else { [Environment]::GetEnvironmentVariable($key) }
        if (-not $value) { throw "Unresolved structural placeholder: $key" }
        # Both generated formats use JSON-compatible quoted strings.
        if ($value -match '[\r\n]') { throw "Invalid multiline structural value: $key" }
        $escaped = ConvertTo-Json -InputObject ([string]$value) -Compress
        return $escaped.Substring(1, $escaped.Length - 2)
    })
    $batch[$name.Replace('.template','')] = $text
}
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
foreach ($name in $batch.Keys) { [IO.File]::WriteAllText((Join-Path $OutputDirectory $name), $batch[$name], [Text.UTF8Encoding]::new($false)) }
$catalog = Join-Path $Repo 'codex\cc-switch-model-catalog.json'
if (Test-Path -LiteralPath $catalog) { Copy-Item -LiteralPath $catalog -Destination (Join-Path $OutputDirectory 'cc-switch-model-catalog.json') }
Write-Host 'Rendered review files only. Live config unchanged; review plugin availability and hooks before merging.'
