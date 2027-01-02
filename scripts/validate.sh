#!/usr/bin/env bash
# Builds and validates the Flux manifests against the Kubernetes and Flux schemas.
# Run from the repo root.
set -euo pipefail

# Keep in step with the versions the clusters run.
FLUX_VERSION=2.10.2
KUBERNETES_VERSION=1.37.1
# Commit of datreeio/CRDs-catalog, which has the schemas for Cilium and other operators.
CRDS_CATALOG_REF=949aa8790a8382b195262b7b0655f7c91989fb62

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

crds_catalog="https://raw.githubusercontent.com/datreeio/CRDs-catalog/${CRDS_CATALOG_REF}"
crds_catalog+="/{{ .Group }}/{{ .ResourceKind }}_{{ .ResourceAPIVersion }}.json"

# Secrets are skipped because SOPS adds a field that strict mode rejects.
# ReplicationSource is skipped because the catalog has an old VolSync schema without "exclude".
check() {
  kubeconform -strict -summary \
    -kubernetes-version "$KUBERNETES_VERSION" \
    -skip CustomResourceDefinition,Secret,ReplicationSource \
    -schema-location default \
    -schema-location "$schemas/{{ .ResourceKind }}{{ .KindSuffix }}.json" \
    -schema-location "$crds_catalog" "$@"
}

echo "--- kubernetes/clusters"
check kubernetes/clusters/*/*.yaml

while IFS= read -r file; do
  dir="$(dirname "$file")"
  echo "--- $dir"
  kubectl kustomize "$dir" | check
done < <(find kubernetes -name kustomization.yaml | sort)
