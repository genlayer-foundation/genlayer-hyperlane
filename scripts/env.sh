# Shared settings. Source this file: `. scripts/env.sh`
# Registries: later takes priority. The local ./registry carries the GenLayer Chain entries until
# hyperlane-xyz/hyperlane-registry PRs #1819 (genlayer) and #1820 (genlayertestnet) are merged.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
HYP_CLI="${HYP_CLI:-npx -y @hyperlane-xyz/cli@46.0.0}"
HYP_UPSTREAM_REGISTRY="${HYP_UPSTREAM_REGISTRY:-https://github.com/hyperlane-xyz/hyperlane-registry}"   # or a local clone (faster)
HYP_REGISTRIES="--registry ${HYP_UPSTREAM_REGISTRY} --registry ${REPO_ROOT}/registry"
# genlayertestnet (4221) or genlayer (42424242)
GENLAYER_CHAIN="${GENLAYER_CHAIN:-genlayertestnet}"
