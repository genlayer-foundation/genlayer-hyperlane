#!/usr/bin/env bash
# Generate the Rust agents' config (chain metadata + core addresses) for the given chains.
# Usage: scripts/agent-config.sh genlayertestnet basesepolia
# --yes accepts the CLI prompt to set interchainGasPaymaster to 0x0: GenLayer Chain has no IGP.
set -euo pipefail
. "$(dirname "$0")/env.sh"
CHAINS="${*:-$GENLAYER_CHAIN basesepolia}"
mkdir -p "${REPO_ROOT}/agents/config"
$HYP_CLI registry agent-config --yes $HYP_REGISTRIES --chains $CHAINS --out "${REPO_ROOT}/agents/config/agent-config.json"
