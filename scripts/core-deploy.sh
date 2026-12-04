#!/usr/bin/env bash
# Deploy a NEW Hyperlane core (private deployments only; the public chains already have one).
# Needs HYP_KEY (deployer private key) in the environment.
set -euo pipefail
. "$(dirname "$0")/env.sh"
: "${HYP_KEY:?set HYP_KEY to the deployer key}"
CHAIN="${1:?usage: core-deploy.sh <chain-name-in-registry> [core-config.yaml]}"
CONFIG="${2:-${REPO_ROOT}/core/core-config.example.yaml}"
$HYP_CLI core deploy $HYP_REGISTRIES --chain "$CHAIN" --config "$CONFIG"
