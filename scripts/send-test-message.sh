#!/usr/bin/env bash
# Send a Hyperlane test message from GenLayer Chain to a destination and wait for delivery.
# Needs HYP_KEY funded with GEN on GenLayer Chain. Add --relay to self-relay (then the key also
# needs gas on the destination).
# The message goes to the destination's testRecipient, which uses the destination Mailbox's
# DEFAULT ISM. If that ISM has no GenLayer validators, delivery will not verify; use your own
# recipient with an ISM (contracts/) instead.  TODO(verify) per destination.
set -euo pipefail
. "$(dirname "$0")/env.sh"
: "${HYP_KEY:?set HYP_KEY}"
DEST="${1:-basesepolia}"; shift || true
$HYP_CLI send message $HYP_REGISTRIES --origin "$GENLAYER_CHAIN" --destination "$DEST" --body "hello from GenLayer" "$@"
