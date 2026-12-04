#!/usr/bin/env bash
# Read the live Hyperlane core config of GenLayer Chain (read-only, no key needed).
set -euo pipefail
. "$(dirname "$0")/env.sh"
MAILBOX=$(awk -F'"' '/^mailbox:/{print $2}' "${REPO_ROOT}/registry/chains/${GENLAYER_CHAIN}/addresses.yaml")
$HYP_CLI core read $HYP_REGISTRIES --chain "$GENLAYER_CHAIN" --mailbox "$MAILBOX" \
  --config "${REPO_ROOT}/core/${GENLAYER_CHAIN}-core-read.yaml"
