#!/usr/bin/env bash
# Single source of truth for the repo checks. Used by GitLab CI and by hand.
# Needs: yamllint, helm (3.x), kustomize (5.x), kubeconform. Optional: trivy.
#   KUBECONFORM_OFFLINE=1  skip schemas that are not available offline (CRDs)
set -euo pipefail
cd "$(dirname "$0")/.."

ENVS="dev uat prod"
SERVICES="$(ls apps)"
RENDER_DIR="$(mktemp -d)"
trap 'rm -rf "$RENDER_DIR"' EXIT

step() { printf '\n==> %s\n' "$*"; }

step "1/7 yamllint"
yamllint -c .yamllint.yaml argocd apps platform kind local .gitlab-ci.yml .yamllint.yaml \
  charts/dotnet-service/Chart.yaml charts/dotnet-service/values.yaml

step "2/7 helm lint (every service x environment)"
for s in $SERVICES; do
  for e in $ENVS; do
    helm lint charts/dotnet-service -f "apps/$s/values.yaml" -f "apps/$s/$e.yaml"
  done
done

step "3/7 helm template (every service x environment)"
for s in $SERVICES; do
  for e in $ENVS; do
    helm template "$s" charts/dotnet-service -n "eventboard-$e" -f "apps/$s/values.yaml" -f "apps/$s/$e.yaml" > "$RENDER_DIR/render-$s-$e.yaml"
    echo "rendered $s $e: $(grep -c '^kind:' "$RENDER_DIR/render-$s-$e.yaml") objects"
  done
done

step "3b/7 helm template (EKS prod: prod.yaml + eks-prod.yaml)"
for s in $SERVICES; do
  if [ -f "apps/$s/eks-prod.yaml" ]; then
    helm lint charts/dotnet-service -f "apps/$s/values.yaml" -f "apps/$s/prod.yaml" -f "apps/$s/eks-prod.yaml"
    helm template "$s" charts/dotnet-service -n eventboard-prod -f "apps/$s/values.yaml" -f "apps/$s/prod.yaml" -f "apps/$s/eks-prod.yaml" > "$RENDER_DIR/render-$s-eks-prod.yaml"
    echo "rendered $s eks-prod: $(grep -c '^kind:' "$RENDER_DIR/render-$s-eks-prod.yaml") objects"
  fi
done

step "4/7 schema guard: image.tag=latest must be rejected"
if helm template web charts/dotnet-service -f apps/web/values.yaml -f apps/web/dev.yaml --set image.tag=latest > /dev/null 2>&1; then
  echo "FAIL: the chart accepted image.tag=latest" >&2
  exit 1
fi
echo "ok: latest is rejected"

step "5/7 kustomize build (platform overlays)"
for e in $ENVS; do
  kustomize build "platform/env/overlays/$e" > "$RENDER_DIR/platform-$e.yaml"
  echo "built platform $e: $(grep -c '^kind:' "$RENDER_DIR/platform-$e.yaml") objects"
done

step "6/7 kubeconform (rendered charts + platform + argocd manifests)"
KC_ARGS=(-strict -summary -kubernetes-version 1.33.0 -schema-location default
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json')
if [ "${KUBECONFORM_OFFLINE:-0}" = "1" ]; then
  KC_ARGS+=(-ignore-missing-schemas)
fi
kubeconform "${KC_ARGS[@]}" "$RENDER_DIR"/render-*.yaml "$RENDER_DIR"/platform-*.yaml argocd/apps argocd/eks argocd/bootstrap/root-app.yaml

step "6b/7 no ':latest' image in any rendered file"
if grep -n ':latest' "$RENDER_DIR"/render-*.yaml "$RENDER_DIR"/platform-*.yaml; then
  echo "FAIL: found :latest" >&2
  exit 1
fi
echo "ok: no :latest"

step "7/7 trivy config (optional)"
if command -v trivy > /dev/null 2>&1; then
  trivy config --exit-code 0 charts/dotnet-service
  trivy config --exit-code 0 platform/env/base
else
  echo "trivy not installed, skipped"
fi

echo
echo "All checks passed."
