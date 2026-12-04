#!/usr/bin/env bash
# Configure a deployed GenLayerInbox on GenLayer Chain (owner only, except `fund`).
#   scripts/inbox-configure.sh route <inbox> <origin-domain> <remote-sender-address> <target-IC>
#   scripts/inbox-configure.sh fees  <inbox> [max-fee-wei]       fee policy from the live FeeManager
#   scripts/inbox-configure.sh fund  <inbox> <amount, e.g. 0.1ether>
#   scripts/inbox-configure.sh quote <inbox> <target-IC>
# Env: DEPLOYER_KEY (owner key), GENLAYER_RPC_URL.
#
# `fees` mirrors genlayer-js 2.2.0 buildEstimatedFeesDistribution defaults: leader 100 and
# validator 200 time units, no appeal rounds, rotations [3], price caps = live price x 120%,
# executionBudgetPerRound = max(5e5, receiptGasPrice x 1e8). For an IC that does real work,
# build the distribution with estimateTransactionFeesForWrite instead and pass it to
# setFeePolicy yourself. TODO(verify): enough execution budget for your IC's handle_message.
set -euo pipefail
. "$(dirname "$0")/env.sh"
META="${REPO_ROOT}/registry/chains/${GENLAYER_CHAIN}/metadata.yaml"
GENLAYER_RPC_URL="${GENLAYER_RPC_URL:-$(awk '/- http:/{print $3; exit}' "$META")}"
export ETH_RPC_URL="$GENLAYER_RPC_URL"
num() { awk '{print $1}'; }
cmd="${1:-}"; INBOX="${2:?inbox address}"
case "$cmd" in
  route)
    : "${DEPLOYER_KEY:?}"
    : "${4:?remote sender address}"
    SENDER32=$(python3 -I -c 'import sys; print("0x" + sys.argv[1].lower().removeprefix("0x").rjust(64, "0"))' "$4")
    cast send "$INBOX" "setRoute(uint32,bytes32,address)" "${3:?origin}" "$SENDER32" "${5:?target IC}" --private-key "$DEPLOYER_KEY" ;;
  fees)
    : "${DEPLOYER_KEY:?}"
    : "${FEE_MANAGER:?set FEE_MANAGER (Bradbury Phase 3: 0x8E8B6194020dB1CbEf9C6c9dcFeE8FfF1e5E33c3)}"
    GPTU=$(cast call "$FEE_MANAGER" "GENPerTimeUnit()(uint256)" | num)
    SUP=$(cast call "$FEE_MANAGER" "storageUnitPrice()(uint256)" | num)
    QGP=$(cast call "$FEE_MANAGER" "quoteGasPrice()(uint256)" | num)
    NGP=$(cast gas-price)
    RGP=$(( QGP > NGP ? QGP : NGP ))
    cap() { echo $(( ($1 * 12000 + 9999) / 10000 )); }
    BUDGET=$(( RGP * 100000000 )); (( BUDGET < 500000 )) && BUDGET=500000
    DIST="(100,200,0,${BUDGET},0,0,[3],$(cap "$GPTU"),$(cap "$SUP"),$(cap "$RGP"))"
    MAXFEE="${3:-100000000000000000}"
    echo "fee policy $DIST, maxRotations 3, validity 3600 s, max fee $MAXFEE wei"
    cast send "$INBOX" "setFeePolicy((uint256,uint256,uint256,uint256,uint256,uint256,uint256[],uint256,uint256,uint256),uint256,uint256,uint256)" \
      "$DIST" 3 3600 "$MAXFEE" --private-key "$DEPLOYER_KEY" ;;
  fund)
    : "${DEPLOYER_KEY:?}"
    cast send "$INBOX" --value "${3:?amount}" --private-key "$DEPLOYER_KEY" ;;
  quote)
    cast call "$INBOX" "quote(address)(uint256,uint256)" "${3:?target IC}" ;;
  *) echo "usage: $0 route|fees|fund|quote <inbox> ..."; exit 1 ;;
esac
