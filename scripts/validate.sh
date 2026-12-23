#!/usr/bin/env bash
# Builds and validates the Flux manifests against the Kubernetes and Flux schemas.
# Run from the repo root.
set -euo pipefail

# Keep in step with the versions the clusters run.
FLUX_VERSION=2.9.6
KUBERNETES_VERSION=1.37.1

# A kustomization.yaml here overrides Flux's auto-discovery and can prune everything.
for cluster in kubernetes/clusters/*/; do
  if [[ -e "${cluster}kustomization.yaml" ]]; then
    echo "ERROR: ${cluster}kustomization.yaml must not exist" >&2
    exit 1
  fi
done

schemas="$(mktemp -d)"
trap 'rm -rf "$schemas"' EXIT
curl -fsSL "https://github.com/fluxcd/flux2/releases/download/v${FLUX_VERSION}/crd-schemas.tar.gz" |
  tar -xz -C "$schemas"

# Secrets are skipped because SOPS adds a field that strict mode rejects.
check() {
  kubeconform -strict -summary \
    -kubernetes-version "$KUBERNETES_VERSION" \
    -skip CustomResourceDefinition,Secret \
    -schema-location default \
    -schema-location "$schemas/{{ .ResourceKind }}{{ .KindSuffix }}.json" "$@"
}

echo "--- kubernetes/clusters"
check kubernetes/clusters/*/*.yaml

while IFS= read -r file; do
  dir="$(dirname "$file")"
  echo "--- $dir"
  kubectl kustomize "$dir" | check
done < <(find kubernetes -name kustomization.yaml | sort)
