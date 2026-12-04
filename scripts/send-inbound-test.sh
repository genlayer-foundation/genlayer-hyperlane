#!/usr/bin/env bash
# Send a Hyperlane message from another chain (default Base Sepolia) to a GenLayerInbox on
# GenLayer Chain, then self-relay it.
#   scripts/send-inbound-test.sh <inbox> [body]
# Env:
#   ORIGIN_KEY      key that dispatches on the origin chain (must be the sender the inbox route allows)
#   HYP_KEY         key that relays on GenLayer Chain (pays GEN gas for Mailbox.process)
#   ORIGIN_CHAIN    Hyperlane chain name, default basesepolia
#   ORIGIN_RPC_URL  default https://sepolia.base.org
#   ORIGIN_MAILBOX  default Base Sepolia Mailbox 0x6966b0E55883d49BFB24539356a2f8A673E02039
#
# The sender is the EOA itself (Mailbox.dispatch called directly), so route the inbox for
# (84532, <ORIGIN_KEY address>). A contract sender works the same way.
# Relaying: no Hyperlane-operated relayer is known to serve basesepolia -> genlayertestnet
# (TODO(verify)), so this script self-relays with `hyperlane status --relay`, which reads the
# origin validator's checkpoint signature and calls process() on GenLayer Chain.
set -euo pipefail
. "$(dirname "$0")/env.sh"
: "${ORIGIN_KEY:?set ORIGIN_KEY}" "${HYP_KEY:?set HYP_KEY}"
INBOX="${1:?inbox address}"; BODY="${2:-hello GenLayer}"
ORIGIN_CHAIN="${ORIGIN_CHAIN:-basesepolia}"
ORIGIN_RPC_URL="${ORIGIN_RPC_URL:-https://sepolia.base.org}"
ORIGIN_MAILBOX="${ORIGIN_MAILBOX:-0x6966b0E55883d49BFB24539356a2f8A673E02039}"
DOMAIN=$(awk '/^domainId:/{print $2}' "${REPO_ROOT}/registry/chains/${GENLAYER_CHAIN}/metadata.yaml")
RECIPIENT=$(python3 -I -c 'import sys; print("0x" + sys.argv[1].lower().removeprefix("0x").rjust(64, "0"))' "$INBOX")
BODY_HEX=$(cast from-utf8 "$BODY")

FEE=$(cast call "$ORIGIN_MAILBOX" "quoteDispatch(uint32,bytes32,bytes)(uint256)" "$DOMAIN" "$RECIPIENT" "$BODY_HEX" --rpc-url "$ORIGIN_RPC_URL" | awk '{print $1}')
echo "dispatch fee on ${ORIGIN_CHAIN}: ${FEE} wei"
TX=$(cast send "$ORIGIN_MAILBOX" "dispatch(uint32,bytes32,bytes)" "$DOMAIN" "$RECIPIENT" "$BODY_HEX" \
  --value "$FEE" --rpc-url "$ORIGIN_RPC_URL" --private-key "$ORIGIN_KEY" --json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["transactionHash"])')
echo "dispatch tx: $TX"

$HYP_CLI status $HYP_REGISTRIES --origin "$ORIGIN_CHAIN" --dispatchTx "$TX" --relay --yes
echo "Now watch the inbox: Forwarded(nonce, target, fee) or Deferred(nonce, target, reason) -> retry(nonce)."
