#Requires -Version 7.4
<#
.SYNOPSIS
  Creates the kind cluster, installs Argo CD, creates all secrets and starts GitOps for dev, uat and prod.

.DESCRIPTION
  Safe to run again. It never overwrites an existing secret
  (Postgres was initialised with the database passwords, a new one would lock you out;
  a new JWT key pair would log every user out).
  Needs PowerShell 7.4 or newer (RSA.ExportPkcs8PrivateKeyPem). Start it with "pwsh", not "powershell".

.PARAMETER ClusterName
  Name of the kind cluster. Must match kind\kind-config.yaml.

.PARAMETER RegistryUser
  Only for PRIVATE GitLab repos and registry: the deploy token user name (scopes read_repository and read_registry).

.PARAMETER RegistryToken
  Only for PRIVATE GitLab repos and registry: the deploy token value.

.EXAMPLE
  .\scripts\bootstrap-kind.ps1

.EXAMPLE
  .\scripts\bootstrap-kind.ps1 -RegistryUser gitlab+deploy-token-1 -RegistryToken $env:GITLAB_DEPLOY_TOKEN
#>
[CmdletBinding()]
param(
    [string]$ClusterName = 'eventboard',
    [string]$RegistryUser = '',
    [string]$RegistryToken = ''
)

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$Environments = @('dev', 'uat', 'prod')

# ---------- helpers ----------
# Native commands do not stop the script by themselves, so every call checks the exit code.

function Invoke-Native {
    # Runs a program, shows its output, and throws if the exit code is not 0.
    param([Parameter(Mandatory)][string]$Exe, [string[]]$ArgumentList = @())
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Exe @ArgumentList | Out-Host
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { throw "Command failed (exit code $code): $Exe $($ArgumentList -join ' ')" }
}

function Get-NativeOutput {
    # Runs a program and returns its output as one string. Throws if the exit code is not 0.
    param([Parameter(Mandatory)][string]$Exe, [string[]]$ArgumentList = @())
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $Exe @ArgumentList
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { throw "Command failed (exit code $code): $Exe $($ArgumentList -join ' ')" }
    return (($out | ForEach-Object { "$_" }) -join "`n")
}

function Test-Native {
    # Returns $true if the program exits with 0. Prints nothing.
    param([Parameter(Mandatory)][string]$Exe, [string[]]$ArgumentList = @())
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Exe @ArgumentList *> $null
        return ($LASTEXITCODE -eq 0)
    }
    finally { $ErrorActionPreference = $prev }
}

function Invoke-NativeWithInput {
    # Sends text to the standard input of a program (used for "kubectl apply -f -").
    param([Parameter(Mandatory)][string]$Exe, [string[]]$ArgumentList = @(), [Parameter(Mandatory)][string]$InputText)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $InputText | & $Exe @ArgumentList | Out-Host
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { throw "Command failed (exit code $code): $Exe $($ArgumentList -join ' ')" }
}

function New-RandomPassword {
    # Letters and digits only (the password goes into a ';'-separated connection string).
    # Uses the cryptographic random generator. 248 = 62 * 4, so there is no modulo bias.
    param([int]$Length = 24)
    $chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'.ToCharArray()
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $buffer = New-Object byte[] 1
    $sb = New-Object System.Text.StringBuilder
    try {
        while ($sb.Length -lt $Length) {
            $rng.GetBytes($buffer)
            if ($buffer[0] -lt 248) { [void]$sb.Append($chars[$buffer[0] % 62]) }
        }
    }
    finally { $rng.Dispose() }
    return $sb.ToString()
}

function Write-Step { param([string]$Text) Write-Host ""; Write-Host "==> $Text" -ForegroundColor Cyan }

function Format-YamlBlock {
    # Indents every line of a multi-line text so it can sit inside a YAML block scalar ("key: |").
    param([Parameter(Mandatory)][string]$Text)
    return (($Text.Trim() -split "`r?`n" | ForEach-Object { "    $_" }) -join "`n")
}

function New-SecretIfMissing {
    # Creates a Secret from a YAML text only when it does not exist yet. The YAML goes in through
    # standard input, so secret values never appear in the process list.
    param(
        [Parameter(Mandatory)][string]$Namespace,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$YamlFactory
    )
    if (Test-Native -Exe 'kubectl' -ArgumentList @('-n', $Namespace, 'get', 'secret', $Name)) {
        Write-Host "Secret $Name exists in $Namespace, keeping it."
        return
    }
    $yaml = & $YamlFactory
    Invoke-NativeWithInput -Exe 'kubectl' -ArgumentList @('create', '-f', '-') -InputText $yaml
    Write-Host "Created secret $Name in $Namespace."
}

function New-DbSecretYaml {
    param([string]$Namespace, [string]$Name, [string]$Username, [string]$Database)
    $pw = New-RandomPassword -Length 24
    return @"
apiVersion: v1
kind: Secret
metadata:
  name: $Name
  namespace: $Namespace
type: Opaque
stringData:
  username: $Username
  password: $pw
  database: $Database
"@
}

# ---------- 1. prerequisites ----------
Write-Step 'Checking tools'
foreach ($tool in @('docker', 'kind', 'kubectl')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "'$tool' was not found on PATH. Install it (see GETTING-STARTED.md), then CLOSE and REOPEN PowerShell so the PATH is reloaded."
    }
}
if (-not (Test-Native -Exe 'docker' -ArgumentList @('info'))) {
    throw 'docker is installed but not running. Is Docker Desktop running? Start it, wait until it says "Engine running", and try again.'
}
$kindVersionText = Get-NativeOutput -Exe 'kind' -ArgumentList @('version')
Write-Host $kindVersionText
if ($kindVersionText -match 'v0\.(\d+)\.') {
    if ([int]$Matches[1] -lt 24) {
        Write-Warning 'kind is older than v0.24. NetworkPolicy may not be enforced. Update kind (winget upgrade Kubernetes.kind).'
    }
}

# ---------- 2. cluster ----------
Write-Step "Cluster '$ClusterName'"
$existing = (Get-NativeOutput -Exe 'kind' -ArgumentList @('get', 'clusters')) -split "`n"
if ($existing -contains $ClusterName) {
    Write-Host "Cluster '$ClusterName' already exists, keeping it."
}
else {
    $kindConfig = Join-Path $RepoRoot 'kind\kind-config.yaml'
    Invoke-Native -Exe 'kind' -ArgumentList @('create', 'cluster', '--config', $kindConfig)
}
$kubeContext = "kind-$ClusterName"
Invoke-Native -Exe 'kubectl' -ArgumentList @('config', 'use-context', $kubeContext)

# ---------- 3. Argo CD ----------
Write-Step 'Installing Argo CD (version is pinned in argocd\bootstrap\kustomization.yaml)'
$argoNs = Get-NativeOutput -Exe 'kubectl' -ArgumentList @('create', 'namespace', 'argocd', '--dry-run=client', '-o', 'yaml')
Invoke-NativeWithInput -Exe 'kubectl' -ArgumentList @('apply', '-f', '-') -InputText $argoNs
# Server-side apply: the Argo CD CRDs are too large for client-side apply.
# The kustomization also applies the Ingress health patch (kind has no load balancer address).
$bootstrapDir = Join-Path $RepoRoot 'argocd\bootstrap'
Invoke-Native -Exe 'kubectl' -ArgumentList @('apply', '-k', $bootstrapDir, '--server-side', '--force-conflicts')
foreach ($deploy in @('argocd-server', 'argocd-repo-server', 'argocd-applicationset-controller')) {
    Invoke-Native -Exe 'kubectl' -ArgumentList @('-n', 'argocd', 'rollout', 'status', "deploy/$deploy", '--timeout=300s')
}
Invoke-Native -Exe 'kubectl' -ArgumentList @('wait', '--for=condition=established', 'crd/applications.argoproj.io', '--timeout=60s')
Invoke-Native -Exe 'kubectl' -ArgumentList @('wait', '--for=condition=established', 'crd/applicationsets.argoproj.io', '--timeout=60s')

# ---------- 4. namespaces and secrets ----------
foreach ($envName in $Environments) {
    $ns = "eventboard-$envName"
    Write-Step "Namespace $ns"
    $nsYaml = Get-NativeOutput -Exe 'kubectl' -ArgumentList @('create', 'namespace', $ns, '--dry-run=client', '-o', 'yaml')
    Invoke-NativeWithInput -Exe 'kubectl' -ArgumentList @('apply', '-f', '-') -InputText $nsYaml
    Invoke-Native -Exe 'kubectl' -ArgumentList @('label', 'namespace', $ns, '--overwrite',
        'pod-security.kubernetes.io/enforce=baseline',
        'pod-security.kubernetes.io/warn=restricted',
        'pod-security.kubernetes.io/audit=restricted')

    # PostgreSQL admin password
    New-SecretIfMissing -Namespace $ns -Name 'postgres-admin' -YamlFactory {
        $pw = New-RandomPassword -Length 24
        @"
apiVersion: v1
kind: Secret
metadata:
  name: postgres-admin
  namespace: $ns
type: Opaque
stringData:
  password: $pw
"@
    }

    # One role and database per service
    New-SecretIfMissing -Namespace $ns -Name 'users-db' -YamlFactory { New-DbSecretYaml -Namespace $ns -Name 'users-db' -Username 'users_app' -Database 'users_db' }
    New-SecretIfMissing -Namespace $ns -Name 'events-db' -YamlFactory { New-DbSecretYaml -Namespace $ns -Name 'events-db' -Username 'events_app' -Database 'events_db' }
    New-SecretIfMissing -Namespace $ns -Name 'engagement-db' -YamlFactory { New-DbSecretYaml -Namespace $ns -Name 'engagement-db' -Username 'engagement_app' -Database 'engagement_db' }

    # RSA key pair for user tokens. Only user-service mounts the private key.
    New-SecretIfMissing -Namespace $ns -Name 'jwt-user-keys' -YamlFactory {
        $rsa = [System.Security.Cryptography.RSA]::Create(2048)
        try {
            $privatePem = Format-YamlBlock -Text $rsa.ExportPkcs8PrivateKeyPem()
            $publicPem = Format-YamlBlock -Text $rsa.ExportSubjectPublicKeyInfoPem()
        }
        finally { $rsa.Dispose() }
        @"
apiVersion: v1
kind: Secret
metadata:
  name: jwt-user-keys
  namespace: $ns
type: Opaque
stringData:
  private.pem: |
$privatePem
  public.pem: |
$publicPem
"@
    }

    # Shared secret for service-to-service tokens (at least 32 characters)
    New-SecretIfMissing -Namespace $ns -Name 'jwt-internal' -YamlFactory {
        $key = New-RandomPassword -Length 64
        @"
apiVersion: v1
kind: Secret
metadata:
  name: jwt-internal
  namespace: $ns
type: Opaque
stringData:
  key: $key
"@
    }

    # Image pull secret (only needed for a private registry)
    if ($RegistryUser -and $RegistryToken) {
        if (Test-Native -Exe 'kubectl' -ArgumentList @('-n', $ns, 'get', 'secret', 'gitlab-registry')) {
            Write-Host 'Secret gitlab-registry exists, keeping.'
        }
        else {
            Invoke-Native -Exe 'kubectl' -ArgumentList @('-n', $ns, 'create', 'secret', 'docker-registry', 'gitlab-registry',
                '--docker-server=registry.gitlab.com', "--docker-username=$RegistryUser", "--docker-password=$RegistryToken")
        }
    }
}
if (-not ($RegistryUser -and $RegistryToken)) {
    Write-Host ''
    Write-Host 'No -RegistryUser/-RegistryToken given: the repos and the registry must be PUBLIC, otherwise images cannot be pulled.' -ForegroundColor Yellow
    Write-Host 'The chart lists imagePullSecrets gitlab-registry. A missing secret only gives a warning event when the registry is public.' -ForegroundColor Yellow
}

# ---------- 5. Argo CD repository credentials (private repos only) ----------
if ($RegistryUser -and $RegistryToken) {
    Write-Step 'Argo CD repository credentials for the whole GitLab group'
    if (Test-Native -Exe 'kubectl' -ArgumentList @('-n', 'argocd', 'get', 'secret', 'gitlab-group-repo-creds')) {
        Write-Host 'Secret gitlab-group-repo-creds exists, keeping it.'
    }
    else {
        $credsYaml = @"
apiVersion: v1
kind: Secret
metadata:
  name: gitlab-group-repo-creds
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repo-creds
type: Opaque
stringData:
  type: git
  url: https://gitlab.com/eventboard2
  username: $RegistryUser
  password: $RegistryToken
"@
        Invoke-NativeWithInput -Exe 'kubectl' -ArgumentList @('create', '-f', '-') -InputText $credsYaml
    }
}

# ---------- 6. start GitOps ----------
Write-Step 'Applying the root Argo CD application'
$rootApp = Join-Path $RepoRoot 'argocd\bootstrap\root-app.yaml'
Invoke-Native -Exe 'kubectl' -ArgumentList @('apply', '-n', 'argocd', '-f', $rootApp)

# ---------- 7. admin password ----------
Write-Step 'Argo CD admin password'
$adminPassword = $null
for ($i = 1; $i -le 30; $i++) {
    if (Test-Native -Exe 'kubectl' -ArgumentList @('-n', 'argocd', 'get', 'secret', 'argocd-initial-admin-secret')) {
        $b64 = Get-NativeOutput -Exe 'kubectl' -ArgumentList @('-n', 'argocd', 'get', 'secret', 'argocd-initial-admin-secret', '-o', 'jsonpath={.data.password}')
        $adminPassword = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
        break
    }
    Start-Sleep -Seconds 2
}
if ($adminPassword) {
    Write-Host "User:     admin"
    Write-Host "Password: $adminPassword"
    Write-Host "(change it in the Argo CD UI, then delete the argocd-initial-admin-secret secret)"
}
else {
    Write-Warning 'argocd-initial-admin-secret was not found. It may have been deleted already. See docs\runbook.md (reset the admin password).'
}

# ---------- 8. next steps ----------
Write-Step 'Done. Next steps'
Write-Host '1. Open the Argo CD UI:'
Write-Host '     kubectl -n argocd port-forward svc/argocd-server 8443:443'
Write-Host '   then browse to https://localhost:8443 (accept the self-signed certificate warning).'
Write-Host '2. Wait until these apps are Healthy:'
Write-Host '     traefik, metrics-server'
Write-Host '     platform-dev, platform-uat, platform-prod   (shared PostgreSQL and database init)'
Write-Host '     web-<env>, user-service-<env>, event-service-<env>, engagement-service-<env>   (12 apps, env = dev, uat, prod)'
Write-Host '   Until the first CI pipelines have pushed images, pods show ImagePullBackOff. That is expected.'
Write-Host '3. Open:'
Write-Host '     http://dev.eventboard.localtest.me/'
Write-Host '     http://uat.eventboard.localtest.me/'
Write-Host '     http://eventboard.localtest.me/version'
