#!/usr/bin/env bash
# Queue a 1,000,000 tUSDC collateral cap on the test vault for one token: ./script/queue.sh CBBTC  or  ./script/queue.sh AERO
set -euo pipefail
cd "$(dirname "$0")/.."
source .env; source deployments/testnet.env
TOKEN=${!1}
ID=$(cast abi-encode 'f(string,address)' collateralToken "$TOKEN")
CALL=$(cast calldata 'increaseAbsoluteCap(bytes,uint256)' "$ID" 1000000000000)
cast send --json --rpc-url "${BASE_RPC:-https://sepolia.base.org}" --private-key "$PRIVATE_KEY" "$VAULT" "submit(bytes)" "$CALL" | jq -r .transactionHash
