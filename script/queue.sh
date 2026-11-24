#!/usr/bin/env bash
# Queue a change on a test vault as its curator.
#   ./script/queue.sh <vault> collateral <token>   a 1,000,000 cap on a collateral token
#   ./script/queue.sh <vault> adapter <address>    a new adapter
#   ./script/queue.sh <vault> wait                 a 1-day wait on cap increases (down from 3)
# Set RPC for Ethereum Sepolia; the default is Base Sepolia.
set -euo pipefail
cd "$(dirname "$0")/.."
source .env
case $2 in
  collateral) CALL=$(cast calldata 'increaseAbsoluteCap(bytes,uint256)' "$(cast abi-encode 'f(string,address)' collateralToken "$3")" 1000000000000) ;;
  adapter) CALL=$(cast calldata 'addAdapter(address)' "$3") ;;
  wait) CALL=$(cast calldata 'decreaseTimelock(bytes4,uint256)' "$(cast sig 'increaseAbsoluteCap(bytes,uint256)')" 86400) ;;
esac
cast send --json --rpc-url "${RPC:-https://sepolia.base.org}" --private-key "$PRIVATE_KEY" "$1" 'submit(bytes)' "$CALL" | jq -r .transactionHash
