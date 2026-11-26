# Compatibility entry: all journeys use the same scanner and deterministic router.
$ErrorActionPreference='Stop'
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'go.ps1')
exit $LASTEXITCODE
