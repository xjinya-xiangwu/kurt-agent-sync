# Create a private environment only after go.ps1 confirms authenticated absence.
[CmdletBinding()]
param([ValidateSet('github')][string]$Backend='github',[string]$RepoName='Agent-sync',[switch]$Auto,[switch]$SkipInstall)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'scripts/new-environment.ps1')
$Target=Join-Path $HOME 'Agent-sync'
$ErrorActionPreference='Continue'
$ownerOut=& gh api user -q .login 2>&1
$ErrorActionPreference='Stop'
if($LASTEXITCODE -ne 0 -or -not $ownerOut){throw 'AUTH_REQUIRED'}
$owner=($ownerOut -join '').Trim();$full="$owner/$RepoName"
# Recheck immediately before creating: unknown never means absent.
$ErrorActionPreference='Continue'
$reposOut=& gh api --paginate 'user/repos?per_page=100&affiliation=owner' --jq '.[].full_name' 2>&1
$ErrorActionPreference='Stop'
if($LASTEXITCODE -ne 0){throw 'REMOTE_QUERY_UNKNOWN'}
if(@($reposOut | Where-Object {$_ -eq $full}).Count){throw 'ENVIRONMENT_ALREADY_EXISTS: rerun go.ps1 to restore'}
$stage=Join-Path $HOME ('Agent-sync.new-'+[guid]::NewGuid().ToString('N'))
New-AgentEnvironment $PSScriptRoot $stage
& git -C $stage init --quiet
if($LASTEXITCODE -ne 0){throw 'INIT_FAILED'}
& git -C $stage config user.name $owner
if($LASTEXITCODE -ne 0){throw 'GIT_IDENTITY_FAILED'}
& git -C $stage config user.email "$owner@users.noreply.github.com"
if($LASTEXITCODE -ne 0){throw 'GIT_IDENTITY_FAILED'}
& git -C $stage add --all
if($LASTEXITCODE -ne 0){throw 'STAGE_FAILED'}
& git -C $stage -c user.name=$owner -c "user.email=$owner@users.noreply.github.com" commit --quiet -m 'Initialize isolated user environment from product code'
if($LASTEXITCODE -ne 0){throw 'COMMIT_FAILED'}
$rules=Join-Path $stage 'lint/secret-patterns.txt'
if(-not(Test-Path -LiteralPath $rules)){throw 'SECRET_RULES_MISSING'}
# Decode git's UTF-8 path output correctly; otherwise non-ASCII skill filenames
# become mojibake and the gate tries to read paths that do not exist on disk.
$prevEnc=[Console]::OutputEncoding
try{
    [Console]::OutputEncoding=[System.Text.UTF8Encoding]::new($false)
    $tracked=@(& git -C $stage -c core.quotepath=false ls-files)
}finally{
    [Console]::OutputEncoding=$prevEnc
}
foreach($line in [IO.File]::ReadAllLines($rules)){
    if($line -match '^\s*#' -or -not $line.Trim()){continue}
    $parts=$line -split "`t",3
    if($parts.Count -lt 3){throw 'INVALID_SECRET_RULE'}
    $rx=if($parts[1] -eq 'i'){'(?i:'+$parts[2]+')'}else{$parts[2]}
    # core.quotepath=false: git otherwise emits non-ASCII filenames as quoted octal
    # escapes, which become illegal Windows paths and break the initial secret gate.
    foreach($name in $tracked){
        $text=[IO.File]::ReadAllText((Join-Path $stage $name))
        if([regex]::IsMatch($text,$rx)){throw ('INITIAL_SECRET_GATE: '+$name+' rule='+$parts[0]+'; value suppressed')}
    }
}
& gh repo create $full --private --source $stage --push
if($LASTEXITCODE -ne 0){throw 'CREATE_RESULT_UNKNOWN: query remote before retry; staged environment preserved'}
# No recursive moves; both paths are explicitly constrained to this user profile.
foreach($p in @($Target,$stage)){
    if((Split-Path -Parent ([IO.Path]::GetFullPath($p))) -ne [IO.Path]::GetFullPath($HOME).TrimEnd('\')){throw 'UNSAFE_TARGET_PATH'}
}
if(Test-Path -LiteralPath $Target){Move-Item -LiteralPath $Target -Destination ($Target+'.backup-'+(Get-Date -Format 'yyyyMMdd-HHmmss'))}
Move-Item -LiteralPath $stage -Destination $Target
Write-Host "Created private environment: $full; original program checkout retained as backup."
if(-not $SkipInstall){& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Target 'go.ps1');if($LASTEXITCODE -ne 0){throw 'DEPLOY_FAILED'}}
