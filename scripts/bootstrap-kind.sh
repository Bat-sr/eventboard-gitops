#!/usr/bin/env bash
# Same as bootstrap-kind.ps1, for Linux, macOS and WSL.
# Safe to run again: it never overwrites an existing secret.
#
# Usage: scripts/bootstrap-kind.sh [-n cluster-name] [-u registry-user -t registry-token]
# Needs: docker, kind, kubectl, openssl
set -euo pipefail

CLUSTER_NAME="eventboard"
REGISTRY_USER=""
REGISTRY_TOKEN=""
ENVIRONMENTS="dev uat prod"

while getopts "n:u:t:" opt; do
  case "$opt" in
    n) CLUSTER_NAME="$OPTARG" ;;
    u) REGISTRY_USER="$OPTARG" ;;
    t) REGISTRY_TOKEN="$OPTARG" ;;
    *) echo "usage: $0 [-n name] [-u registry-user -t registry-token]" >&2; exit 2 ;;
  esac
done

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

step() { printf '\n==> %s\n' "$*"; }

# random_password <length>: letters and digits only (the password goes into a ';'-separated connection string).
random_password() { LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"; }

# secret_exists <namespace> <name>
secret_exists() { kubectl -n "$1" get secret "$2" > /dev/null 2>&1; }

# create_db_secret <namespace> <name> <username> <database>
create_db_secret() {
  local ns="$1" name="$2" user="$3" db="$4" pw
  if secret_exists "$ns" "$name"; then
    echo "Secret $name exists in $ns, keeping it."
    return
  fi
  pw="$(random_password 24)"
  # The password goes in through standard input, not on the command line.
  kubectl create -f - << YAML
apiVersion: v1
kind: Secret
metadata:
  name: $name
  namespace: $ns
type: Opaque
stringData:
  username: $user
  password: $pw
  database: $db
YAML
  echo "Created secret $name in $ns."
}

# ---------- 1. prerequisites ----------
step "Checking tools"
for tool in docker kind kubectl openssl; do
  command -v "$tool" > /dev/null 2>&1 || { echo "'$tool' was not found on PATH." >&2; exit 1; }
done
docker info > /dev/null 2>&1 || { echo "docker is installed but not running. Start Docker and try again." >&2; exit 1; }
kind version

# ---------- 2. cluster ----------
step "Cluster '$CLUSTER_NAME'"
existing_clusters="$(kind get clusters 2> /dev/null || true)"
if grep -qx "$CLUSTER_NAME" <<< "$existing_clusters"; then
  echo "Cluster '$CLUSTER_NAME' already exists, keeping it."
else
  kind create cluster --config "$REPO_ROOT/kind/kind-config.yaml"
fi
kubectl config use-context "kind-$CLUSTER_NAME"

# ---------- 3. Argo CD ----------
step "Installing Argo CD (version is pinned in argocd/bootstrap/kustomization.yaml)"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
# Server-side apply: the Argo CD CRDs are too large for client-side apply.
# The kustomization also applies the Ingress health patch (kind has no load balancer address).
kubectl apply -k "$REPO_ROOT/argocd/bootstrap" --server-side --force-conflicts
for deploy in argocd-server argocd-repo-server argocd-applicationset-controller; do
  kubectl -n argocd rollout status "deploy/$deploy" --timeout=300s
done
kubectl wait --for=condition=established crd/applications.argoproj.io --timeout=60s
kubectl wait --for=condition=established crd/applicationsets.argoproj.io --timeout=60s

# ---------- 4. namespaces and secrets ----------
for env_name in $ENVIRONMENTS; do
  ns="eventboard-$env_name"
  step "Namespace $ns"
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
  kubectl label namespace "$ns" --overwrite \
    pod-security.kubernetes.io/enforce=baseline \
    pod-security.kubernetes.io/warn=restricted \
    pod-security.kubernetes.io/audit=restricted

  # PostgreSQL admin password
  if secret_exists "$ns" postgres-admin; then
    echo "Secret postgres-admin exists in $ns, keeping it."
  else
    pw="$(random_password 24)"
    kubectl create -f - << YAML
apiVersion: v1
kind: Secret
metadata:
  name: postgres-admin
  namespace: $ns
type: Opaque
stringData:
  password: $pw
YAML
    unset pw
  fi

  # One role and database per service
  create_db_secret "$ns" users-db users_app users_db
  create_db_secret "$ns" events-db events_app events_db
  create_db_secret "$ns" engagement-db engagement_app engagement_db

  # RSA key pair for user tokens. Only user-service mounts the private key.
  if secret_exists "$ns" jwt-user-keys; then
    echo "Secret jwt-user-keys exists in $ns, keeping it."
  else
    key_dir="$(mktemp -d)"
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$key_dir/private.pem" 2> /dev/null
    openssl pkey -in "$key_dir/private.pem" -pubout -out "$key_dir/public.pem"
    private_pem="$(sed 's/^/    /' "$key_dir/private.pem")"
    public_pem="$(sed 's/^/    /' "$key_dir/public.pem")"
    rm -rf "$key_dir"
    kubectl create -f - << YAML
apiVersion: v1
kind: Secret
metadata:
  name: jwt-user-keys
  namespace: $ns
type: Opaque
stringData:
  private.pem: |
$private_pem
  public.pem: |
$public_pem
YAML
    unset private_pem public_pem
  fi

  # Shared secret for service-to-service tokens (at least 32 characters)
  if secret_exists "$ns" jwt-internal; then
    echo "Secret jwt-internal exists in $ns, keeping it."
  else
    internal_key="$(random_password 64)"
    kubectl create -f - << YAML
apiVersion: v1
kind: Secret
metadata:
  name: jwt-internal
  namespace: $ns
type: Opaque
stringData:
  key: $internal_key
YAML
    unset internal_key
  fi

  # Image pull secret (only needed for a private registry)
  if [ -n "$REGISTRY_USER" ] && [ -n "$REGISTRY_TOKEN" ]; then
    if secret_exists "$ns" gitlab-registry; then
      echo "Secret gitlab-registry exists, keeping."
    else
      kubectl -n "$ns" create secret docker-registry gitlab-registry \
        --docker-server=registry.gitlab.com \
        --docker-username="$REGISTRY_USER" \
        --docker-password="$REGISTRY_TOKEN"
    fi
  fi
done

# ---------- 5. Argo CD repository credentials (private repos only) ----------
if [ -n "$REGISTRY_USER" ] && [ -n "$REGISTRY_TOKEN" ]; then
  step "Argo CD repository credentials for the whole GitLab group"
  if secret_exists argocd gitlab-group-repo-creds; then
    echo "Secret gitlab-group-repo-creds exists, keeping it."
  else
    kubectl create -f - << YAML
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
  username: $REGISTRY_USER
  password: $REGISTRY_TOKEN
YAML
  fi
else
  echo
  echo "No -u/-t given: the repos and the registry must be PUBLIC, otherwise images cannot be pulled."
fi

# ---------- 6. start GitOps ----------
step "Applying the root Argo CD application"
kubectl apply -n argocd -f "$REPO_ROOT/argocd/bootstrap/root-app.yaml"

# ---------- 7. admin password ----------
step "Argo CD admin password"
admin_password=""
for _ in $(seq 1 30); do
  if kubectl -n argocd get secret argocd-initial-admin-secret > /dev/null 2>&1; then
    admin_password="$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
    break
  fi
  sleep 2
done
if [ -n "$admin_password" ]; then
  echo "User:     admin"
  echo "Password: $admin_password"
  echo "(change it in the Argo CD UI, then delete the argocd-initial-admin-secret secret)"
else
  echo "argocd-initial-admin-secret was not found. See docs/runbook.md (reset the admin password)." >&2
fi

# ---------- 8. next steps ----------
step "Done. Next steps"
cat << 'TXT'
1. Open the Argo CD UI:
     kubectl -n argocd port-forward svc/argocd-server 8443:443
   then browse to https://localhost:8443 (accept the self-signed certificate warning).
2. Wait until these apps are Healthy:
     traefik, metrics-server
     platform-dev, platform-uat, platform-prod   (shared PostgreSQL and database init)
     web-<env>, user-service-<env>, event-service-<env>, engagement-service-<env>   (12 apps)
   Until the first CI pipelines have pushed images, pods show ImagePullBackOff. That is expected.
3. Open:
     http://dev.eventboard.localtest.me/
     http://uat.eventboard.localtest.me/
     http://eventboard.localtest.me/version
TXT
