<#
.SYNOPSIS
  Replaces the placeholder GITLAB_GROUP with your real GitLab group path in this repo.

.DESCRIPTION
  Changes every text file in the gitops repo that contains GITLAB_GROUP (apps\*\values.yaml, argocd\*,
  scripts\*, local\*, docs\*). Works in Windows PowerShell 5.1 and PowerShell 7.
  Run it once, then commit and push. The service repos need no change: their pipelines use CI_PROJECT_NAMESPACE.

.PARAMETER Group
  Your GitLab group path in lowercase, for example: bat-eventboard

.EXAMPLE
  .\scripts\set-gitlab-group.ps1 -Group bat-eventboard
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Group
)

$ErrorActionPreference = 'Stop'

if ($Group -cnotmatch '^[a-z0-9][a-z0-9_.-]*$') {
    throw "Group '$Group' is not valid. Use lowercase letters, digits, '-', '_' or '.' only (GitLab URLs are lowercase)."
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$extensions = @('.yaml', '.yml', '.ps1', '.sh', '.md', '.json', '.js', '.example')

$files = Get-ChildItem -Path $repoRoot -Recurse -File -Force |
    Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' } |
    Where-Object { $extensions -contains $_.Extension.ToLowerInvariant() -or $_.Name -eq '.env.example' }

$changed = 0
foreach ($file in $files) {
    # This script mentions the placeholder in its own text, so it is skipped.
    if ($file.FullName -eq $PSCommandPath) { continue }
    $text = [System.IO.File]::ReadAllText($file.FullName)
    if ($text.Contains('GITLAB_GROUP')) {
        $text = $text.Replace('GITLAB_GROUP', $Group)
        [System.IO.File]::WriteAllText($file.FullName, $text, $utf8NoBom)
        Write-Host "updated  $($file.FullName)"
        $changed++
    }
}
Write-Host ""
Write-Host "Done. $changed file(s) changed. Commit and push them."
if ($changed -eq 0) { Write-Host "No placeholder found (already done?)." }
