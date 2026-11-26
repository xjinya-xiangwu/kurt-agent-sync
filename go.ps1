# First-run router. Program download, user environment, and device binding are independent.
[CmdletBinding()]
param([switch]$ScanOnly,[switch]$Json)
$ErrorActionPreference='Stop'
$Seed=$PSScriptRoot
. (Join-Path $Seed 'scripts/router-core.ps1')
$Target=Join-Path $HOME 'Agent-sync'
$StatePath=Join-Path $HOME '.agent-sync/device.json'
function Ensure-Tool([string]$Name,[string]$Package) {
    if (Get-Command $Name -ErrorAction SilentlyContinue) { return }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "DEPENDENCY_REQUIRED: $Name; automatic installer unavailable" }
    & winget install --id $Package -e --silent --accept-source-agreements --accept-package-agreements | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "DEPENDENCY_INSTALL_FAILED: $Name" }
    $env:Path=[Environment]::GetEnvironmentVariable('Path','Machine')+';'+[Environment]::GetEnvironmentVariable('Path','User')
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) { throw "DEPENDENCY_RESTART_REQUIRED: $Name" }
}
function Scan-AgentEnvironment {
    $ErrorActionPreference='Continue'
    $checkout=if(Get-Command git -ErrorAction SilentlyContinue){Get-AgentCheckout $Target}else{'UNKNOWN'}
    $state=$null
    if(Test-Path -LiteralPath $StatePath){try{$state=Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json}catch{throw 'INVALID_DEVICE_STATE: preserve state and inspect locally'}}
    $owner='';$auth='UNKNOWN';$remote='UNKNOWN';$full='';$origin='';$clean=$true;$match=$true
    if(Get-Command gh -ErrorAction SilentlyContinue){
        & gh auth status *> $null
        if($LASTEXITCODE -eq 0){
            $ownerOut=& gh api user -q .login 2>&1
            if($LASTEXITCODE -eq 0 -and $ownerOut){$owner=($ownerOut -join '').Trim();$auth='READY'}
        }
    }
    if($checkout -eq 'VALID'){
        $origin=& git -C $Target remote get-url origin 2>&1
        if($LASTEXITCODE -ne 0){$origin=''}
                $changes=@(& git -c core.quotepath=false -C $Target status --porcelain)
        $assetRx='^(zcode/skills|zcode/memories-projects|codex/memories|projects/workspace-default|projects/trusted-projects.md|broadcast|contexts|tests|arbitration-index\.jsonl)(/|$)'
        $outside=@($changes | Where-Object {$_.Length -gt 3 -and $_.Substring(3) -notmatch $assetRx})
        $clean=($outside.Count -eq 0)
        # Unbound checkout changes are never silently adopted or moved.
        if(-not $state -and $changes.Count){$clean=$false}
        foreach($p in @('rebase-merge','rebase-apply','MERGE_HEAD')){
            $gp=& git -C $Target rev-parse --git-path $p
            if(-not [IO.Path]::IsPathRooted($gp)){$gp=Join-Path $Target $gp}
            if(Test-Path -LiteralPath $gp){$clean=$false}
        }
    }
    if($state){
        if($state.schema -ne 'agent-sync-device/1' -or $state.owner -ne $owner -or $state.origin -ne $origin -or $state.checkout -ne $Target){$match=$false}
    }
    if($auth -eq 'READY'){
        $full=if($state){$state.environment}else{"$owner/Agent-sync"}
        if($full -notmatch ('^'+[regex]::Escape($owner)+'/[A-Za-z0-9_.-]+$')){$match=$false}
        else{
            # REST status distinguishes a successful empty enumeration from unknown/network/permission errors.
            $reposOut=& gh api --paginate 'user/repos?per_page=100&affiliation=owner' --jq '.[] | {full_name: .full_name, private: .private}' 2>&1
            if($LASTEXITCODE -eq 0){
                $repos=@($reposOut | ForEach-Object {$_ | ConvertFrom-Json})
                $found=@($repos | Where-Object {$_.full_name -eq $full})
                if($found.Count -eq 1 -and $found[0].private){$remote='FOUND'}
                elseif($found.Count){$match=$false}
                else{$remote='ABSENT'}
            }
        }
    }
    $bound=[bool]$state
    $healthy=$false
    if($checkout -eq 'VALID'){
        $ownOrigin=$origin -eq "https://github.com/$full.git" -or $origin -eq "git@github.com:$full.git"
        if($bound -and -not $ownOrigin){$match=$false}
        if($ownOrigin -and $remote -eq 'FOUND' -and (Get-AgentDeploymentHealth $Target $HOME)){
            # Upgrade pre-v2 devices only with verified owner, origin and actual deployed assets.
            if(-not $state){$bound=$true}
            $healthy=($null -eq $state -or $state.status -eq 'READY')
        }
    }
    $e=@{Checkout=$checkout;Bound=$bound;Healthy=$healthy;Remote=$remote;Auth=$auth;IdentityMatch=$match;GitClean=$clean}
    $decision=Select-AgentRoute $e
    return @{schema='agent-sync-scan/1';route=$decision.route;reason=$decision.reason;evidence=$e;owner=$owner;environment=$full;origin=$origin;checkout=$Target;state=$state}
}
$routerLock=$null
try{
    if(-not $ScanOnly){
        $stateRoot=Split-Path -Parent $StatePath
        New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
        try{$routerLock=[IO.File]::Open((Join-Path $stateRoot 'router.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)}catch{throw 'ROUTER_BUSY: another routing transaction is running'}
    }
    if(-not $ScanOnly){Ensure-Tool git Git.Git;Ensure-Tool gh GitHub.cli}
    $scan=Scan-AgentEnvironment
    if(-not $ScanOnly -and $scan.evidence.Auth -ne 'READY'){
        Write-Host 'WAIT_AUTH: GitHub browser authorization required; route will be recalculated afterwards.'
        & gh auth login --hostname github.com --git-protocol https --web
        if($LASTEXITCODE -ne 0){throw 'AUTH_REQUIRED: authorization not completed'}
        $scan=Scan-AgentEnvironment
    }
    if($Json){@{schema=$scan.schema;route=$scan.route;reason=$scan.reason;evidence=$scan.evidence;owner=$scan.owner;environment=$scan.environment;checkout=$scan.checkout} | ConvertTo-Json -Depth 6}
    else{Write-Host ("route={0} reason={1}" -f $scan.route,$scan.reason);$scan.evidence | ConvertTo-Json -Compress | Write-Host}
    if($ScanOnly){return}
    if($scan.route -eq 'WAIT'){Write-Host 'No mutation performed. Resolve the reported evidence boundary and rerun.';exit 2}
    & gh auth setup-git --hostname github.com
    if($LASTEXITCODE -ne 0){throw 'GIT_AUTH_SETUP_FAILED'}
    if($scan.route -eq 'R1'){
        # Create from an explicit portable code allowlist, never from personal memories/history.
        & (Join-Path $Seed 'onboard.ps1') -Backend github -Auto -SkipInstall
        if($LASTEXITCODE -ne 0){throw 'ONBOARD_FAILED'}
    }elseif($scan.route -eq 'R2'){
        $desired="https://github.com/$($scan.environment).git"
        if($scan.origin -ne $desired -and $scan.origin -ne "git@github.com:$($scan.environment).git"){
            $stage=Join-Path $HOME ('Agent-sync.restore-'+[guid]::NewGuid().ToString('N'))
            & gh repo clone $scan.environment $stage
            if($LASTEXITCODE -ne 0){throw 'RESTORE_CLONE_FAILED: existing checkout untouched'}
            if((Get-AgentCheckout $stage) -ne 'VALID' -or -not(Test-Path -LiteralPath (Join-Path $stage 'install.ps1'))){throw 'INVALID_RESTORE_PAYLOAD'}
            if((Split-Path -Parent ([IO.Path]::GetFullPath($stage))) -ne [IO.Path]::GetFullPath($HOME).TrimEnd('\')){throw 'UNSAFE_RESTORE_PATH'}
            if(Test-Path -LiteralPath $Target){Move-Item -LiteralPath $Target -Destination ($Target+'.backup-'+(Get-Date -Format 'yyyyMMdd-HHmmss'))}
            Move-Item -LiteralPath $stage -Destination $Target
        }
    }
    $state=@{schema='agent-sync-device/1';owner=$scan.owner;environment=$scan.environment;checkout=$Target;origin=(& git -C $Target remote get-url origin);device_id=if($scan.state){$scan.state.device_id}else{[guid]::NewGuid().ToString('N')};status='DEPLOYING';route=$scan.route}
    Save-AgentState $StatePath $state
    $preserved=Join-Path $HOME ('.agent-sync/preserved/'+$state.device_id)
    foreach($agent in @('.zcode','.codex','.claude','.cursor','.workbuddy')){
        $skills=Join-Path $HOME "$agent/skills"
        $item=Get-Item -LiteralPath $skills -ErrorAction SilentlyContinue
        if($item -and -not $item.LinkType){
            $dest=Join-Path $preserved $agent
            if(-not(Test-Path -LiteralPath $dest)){
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
                Copy-Item -LiteralPath $skills -Destination $dest -Recurse
                Write-Host "skills preserved locally; adoption=PENDING_REVIEW ($agent)"
            }
        }
    }
    # Isolated process: child exit cannot escape checkpoint/error handling.
    $action=if($scan.route -eq 'R3'){'sync'}else{'pull'}
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Target 'sync.ps1') -Action $action
    if($LASTEXITCODE -ne 0){throw "SYNC_FAILED: exit=$LASTEXITCODE; checkpoint remains DEPLOYING"}
    if(-not(Get-AgentDeploymentHealth $Target $HOME)){throw 'DEPLOYMENT_VERIFICATION_FAILED'}
    $state.status='READY';$state.revision=(& git -C $Target rev-parse HEAD);Save-AgentState $StatePath $state
    Write-Host 'deployment=READY; session_load=PENDING; tool_validation=PENDING; outcome_comparison=NOT_COMPARABLE'
    Write-Host 'Daily: asyn (new terminal). Credential and MCP setup remain separate acceptance steps.'
}catch{Write-Host ('FAILED: '+$_.Exception.Message);exit 1}
finally{if($routerLock){$routerLock.Dispose()}}
