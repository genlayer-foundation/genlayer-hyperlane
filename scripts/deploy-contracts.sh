#!/usr/bin/env bash
# Deploy the sample contracts with Foundry.
#   outbox   -> on GenLayer Chain:   scripts/deploy-contracts.sh outbox
#   receiver -> on destination:      scripts/deploy-contracts.sh receiver <genlayer-contract-address> <outbox-address>
#   inbox    -> on GenLayer Chain:   scripts/deploy-contracts.sh inbox [owner]   (inbound: other chain -> GenLayer)
# Env: DEPLOYER_KEY (private key), GENLAYER_RPC_URL, DEST_RPC_URL, DEST_MAILBOX, DEST_ISM,
#      INBOX_ISM (inbox ISM on GenLayer Chain; default: message-ID multisig of Hyperlane's
#      Base Sepolia validator, testnet only)
set -euo pipefail
. "$(dirname "$0")/env.sh"
: "${DEPLOYER_KEY:?set DEPLOYER_KEY}"
ADDR="${REPO_ROOT}/registry/chains/${GENLAYER_CHAIN}/addresses.yaml"
META="${REPO_ROOT}/registry/chains/${GENLAYER_CHAIN}/metadata.yaml"
GENLAYER_MAILBOX=$(awk -F'"' '/^mailbox:/{print $2}' "$ADDR")
GENLAYER_DOMAIN=$(awk '/^domainId:/{print $2}' "$META")
GENLAYER_RPC_URL="${GENLAYER_RPC_URL:-$(awk '/- http:/{print $3; exit}' "$META")}"
cd "${REPO_ROOT}/contracts"
case "${1:-}" in
  outbox)
    forge create src/GenLayerOutbox.sol:GenLayerOutbox --broadcast \
      --rpc-url "$GENLAYER_RPC_URL" --private-key "$DEPLOYER_KEY" --constructor-args "$GENLAYER_MAILBOX" ;;
  receiver)
    : "${DEST_RPC_URL:?}" "${DEST_MAILBOX:?}" "${DEST_ISM:?}"
    forge create src/OutcomeReceiver.sol:OutcomeReceiver --broadcast \
      --rpc-url "$DEST_RPC_URL" --private-key "$DEPLOYER_KEY" \
      --constructor-args "$DEST_MAILBOX" "$GENLAYER_DOMAIN" "${3:?outbox address}" "${2:?genlayer contract address}" "$DEST_ISM" ;;
  inbox)
    # 0x83C5…3Cc7 = staticMessageIdMultisigIsm([0x3c659E0FE8d01B80d7828b421630085777346e7c], 1) on
    # genlayertestnet (Hyperlane's Base Sepolia validator, 1 of 1). Checked on chain 2026-12-04.
    INBOX_ISM="${INBOX_ISM:-0x83C5D8d82cA30c0d45007BE15ce480674CAA3Cc7}"
    OWNER="${2:-$(cast wallet address --private-key "$DEPLOYER_KEY")}"
    forge create src/GenLayerInbox.sol:GenLayerInbox --broadcast \
      --rpc-url "$GENLAYER_RPC_URL" --private-key "$DEPLOYER_KEY" \
      --constructor-args "$GENLAYER_MAILBOX" "$INBOX_ISM" "$OWNER" ;;
  *) echo "usage: $0 outbox | receiver <genlayer-contract> <outbox> | inbox [owner]"; exit 1 ;;
esac
