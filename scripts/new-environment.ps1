# Build a new user's repository from product code, not the seed user's data or Git history.
function New-AgentEnvironment([string]$Seed,[string]$Destination) {
    if(Test-Path -LiteralPath $Destination){throw 'NEW_ENVIRONMENT_TARGET_EXISTS'}
    New-Item -ItemType Directory -Path $Destination | Out-Null
    $files=@('go.ps1','install.ps1','setup-mcp.ps1','sync.ps1','bootstrap.ps1','onboard.ps1','.gitignore','.gitattributes','routes.json','templates/context-packet.json','zcode/skills/agent-context/SKILL.md','context.ps1','scripts/context-core.ps1','scripts/router-core.ps1','scripts/sync-core.ps1','scripts/asset-merge.ps1','scripts/credentials.ps1','scripts/new-environment.ps1','bin/asyn.cmd','bin/asyn','lint/pre-push.sh','lint/secret-patterns.txt','mcp/mcp-servers.json','mcp/FORMATS.md')
    foreach($rel in $files){
        $source=Join-Path $Seed $rel
        if(-not(Test-Path -LiteralPath $source)){throw "MISSING_PRODUCT_FILE: $rel"}
        $dst=Join-Path $Destination $rel
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
        Copy-Item -LiteralPath $source -Destination $dst
    }
    foreach($rel in @('zcode/memories-projects','codex/memories','projects/workspace-default','global','environment')){
        New-Item -ItemType Directory -Force -Path (Join-Path $Destination $rel) | Out-Null
        [IO.File]::WriteAllText((Join-Path $Destination "$rel/.gitkeep"),'')
    }
    # Public distribution source: install the full sanitized skill set and the public
    # global instructions, so the friend's R1 environment is usable instead of empty.
    # Every skill here is already scanned; no personal directory or Git history is copied.
    $skillsSrc=Join-Path $Seed 'zcode\skills'
    $skillsDst=Join-Path $Destination 'zcode\skills'
    if(-not(Test-Path -LiteralPath $skillsSrc)){throw 'MISSING_SKILLS_SOURCE'}
    New-Item -ItemType Directory -Force -Path $skillsDst | Out-Null
    Get-ChildItem -LiteralPath $skillsSrc -Force | Copy-Item -Destination $skillsDst -Recurse -Force
    Copy-Item -LiteralPath (Join-Path $Seed 'global\AGENTS.md') -Destination (Join-Path $Destination 'global\AGENTS.md') -Force
    [IO.File]::WriteAllText((Join-Path $Destination 'codex/hooks.json'),'{}')
    [IO.File]::WriteAllText((Join-Path $Destination 'arbitration-index.jsonl'),'')
    [IO.File]::WriteAllText((Join-Path $Destination 'AGENTS.md'),'# Agent-sync user environment'+"`n"+'Use go.ps1 for R1/R2/R3/RR/WAIT. Never publish private data or credentials.'+"`n")
    [IO.File]::WriteAllText((Join-Path $Destination 'README.md'),'# Private user environment'+"`n"+'Daily Windows sync: asyn. Credential setup and fresh-session/tool validation remain separate.'+"`n")
    # Explicit code allowlist; personal skills must be adopted separately after review.
}
