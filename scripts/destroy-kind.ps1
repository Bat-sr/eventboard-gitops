<#
.SYNOPSIS
  Deletes the kind cluster. All data in it (databases, Argo CD state) is lost.
#>
[CmdletBinding()]
param(
    [string]$ClusterName = 'eventboard'
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command kind -ErrorAction SilentlyContinue)) {
    throw "'kind' was not found on PATH. Reopen PowerShell and try again."
}

& kind delete cluster --name $ClusterName
if ($LASTEXITCODE -ne 0) { throw "kind delete cluster failed (exit code $LASTEXITCODE)" }
Write-Host "Cluster '$ClusterName' deleted."
