<#
.SYNOPSIS
  Clones the six EventBoard repos side by side, so local\docker-compose.yml can build all services.

.PARAMETER Group
  Your GitLab group path, for example: bat-eventboard

.PARAMETER TargetDir
  Folder that will contain the six repo folders. Default: the parent of the gitops repo.

.EXAMPLE
  .\local\clone-all.ps1 -Group bat-eventboard
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Group,
    [string]$TargetDir = ''
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    throw "'git' was not found on PATH. Install Git for Windows, then reopen PowerShell."
}

if (-not $TargetDir) {
    $gitopsRoot = Split-Path -Parent $PSScriptRoot
    $TargetDir = Split-Path -Parent $gitopsRoot
}
if (-not (Test-Path -LiteralPath $TargetDir)) {
    New-Item -ItemType Directory -Path $TargetDir | Out-Null
}

$repos = @('ci-templates', 'gitops', 'user-service', 'event-service', 'engagement-service', 'web')
foreach ($repo in $repos) {
    $path = Join-Path $TargetDir $repo
    if (Test-Path -LiteralPath $path) {
        Write-Host "exists, skipped  $path"
        continue
    }
    $url = "https://gitlab.com/$Group/$repo.git"
    Write-Host "cloning $url"
    & git clone $url $path
    if ($LASTEXITCODE -ne 0) { throw "git clone failed for $url (exit code $LASTEXITCODE)" }
}
Write-Host ""
Write-Host "Done. Repos are in $TargetDir"
