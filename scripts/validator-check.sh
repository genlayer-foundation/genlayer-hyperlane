#!/usr/bin/env bash
# Check that validator addresses have announced their checkpoint location on GenLayer Chain.
# Usage: scripts/validator-check.sh 0xValidator [0xValidator...]
set -euo pipefail
. "$(dirname "$0")/env.sh"
$HYP_CLI validator check $HYP_REGISTRIES --chain "$GENLAYER_CHAIN" --validators "$@"
