#!/usr/bin/env bash
# The testnet loop: a Morpho Vault V2 on Base Sepolia, the watcher on Reactive Lasna, the exit contract back on Base Sepolia.
# Needs PRIVATE_KEY in .env, funded with Base Sepolia ETH. Writes addresses to deployments/testnet.env.
set -euo pipefail
cd "$(dirname "$0")/.."
source .env
BASE=${BASE_RPC:-https://sepolia.base.org}
LASNA=${LASNA_RPC:-https://lasna-rpc.rnk.dev/}
FACTORY=0xE3a2CEbca662d99D0F279aF13a6bb8c9825D2ea0
PROXY=0x476F44b11F5C942c58f4c8E3d0300E5710743585
FAUCET=0x2afaFD298b23b62760711756088F75B7409f5967
ME=$(cast wallet address "$PRIVATE_KEY")
OUT=deployments/testnet.env
mkdir -p deployments; touch "$OUT"; source "$OUT"
save() { [ -n "$2" ] || { echo "$1: empty, stopping" >&2; exit 1; }; echo "$1=$2" >> "$OUT"; export "$1=$2"; echo "$1=$2"; }
send() { local rpc=$1 h; shift; h=$(cast send --json --rpc-url "$rpc" --private-key "$PRIVATE_KEY" "$@" | jq -r 'select(.status == "0x1") | .transactionHash'); [ -n "$h" ] && echo "$h"; }
# --constructor-args takes every argument after it, so it goes last.
create() { local rpc=$1 c=$2 a; shift 2; a=$(forge create --json --rpc-url "$rpc" --private-key "$PRIVATE_KEY" --broadcast "$c" "$@" | jq -r .deployedTo); [ -n "$a" ] && [ "$a" != null ] && echo "$a"; }

# lREACT for the watcher: 1 Base Sepolia ETH buys 100.
if [ -z "${FAUCET_TX:-}" ]; then save FAUCET_TX "$(send "$BASE" $FAUCET 'request(address)' "$ME" --value 0.05ether)"; fi

if [ -z "${USDC:-}" ]; then save USDC "$(create "$BASE" test/MockToken.sol:MockToken --constructor-args 'Test USD Coin' tUSDC 6)"; fi
if [ -z "${CBBTC:-}" ]; then save CBBTC "$(create "$BASE" test/MockToken.sol:MockToken --constructor-args 'Test Coinbase BTC' tcbBTC 8)"; fi
if [ -z "${AERO:-}" ]; then save AERO "$(create "$BASE" test/MockToken.sol:MockToken --constructor-args 'Test Aerodrome' tAERO 18)"; fi

if [ -z "${VAULT:-}" ]; then
  SALT=$(cast keccak "proviso-$(date +%s)")
  VAULT=$(cast call --rpc-url "$BASE" $FACTORY 'createVaultV2(address,address,bytes32)(address)' "$ME" "$USDC" "$SALT" --from "$ME")
  send "$BASE" $FACTORY 'createVaultV2(address,address,bytes32)' "$ME" "$USDC" "$SALT" >/dev/null
  save VAULT "$VAULT"
  send "$BASE" "$VAULT" 'setCurator(address)' "$ME" >/dev/null
  # A fresh vault has no wait on anything. Give both cap increases a 3-day wait, as Steakhouse High Yield USDC has.
  for SIG in 'increaseAbsoluteCap(bytes,uint256)' 'increaseRelativeCap(bytes,uint256)'; do
    CALL=$(cast calldata 'increaseTimelock(bytes4,uint256)' "$(cast sig "$SIG")" 259200)
    send "$BASE" "$VAULT" 'submit(bytes)' "$CALL" >/dev/null
    send "$BASE" "$VAULT" "$CALL" >/dev/null
  done
  send "$BASE" "$USDC" 'mint(address,uint256)' "$ME" 100000000 >/dev/null
  send "$BASE" "$USDC" 'approve(address,uint256)' "$VAULT" 100000000 >/dev/null
  save DEPOSIT_TX "$(send "$BASE" "$VAULT" 'deposit(uint256,address)' 100000000 "$ME")"
fi

if [ -z "${WATCHER:-}" ]; then save WATCHER "$(create "$LASNA" src/ProvisoWatcher.sol:ProvisoWatcher --value 2ether --constructor-args 84532 "$VAULT")"; fi
if [ -z "${EXIT:-}" ]; then
  save EXIT "$(create "$BASE" src/ProvisoExit.sol:ProvisoExit --value 0.01ether --constructor-args $PROXY "$WATCHER" "$VAULT" "[$CBBTC]")"
  save SET_EXIT_TX "$(send "$LASNA" "$WATCHER" 'setExit(address)' "$EXIT")"
  save APPROVE_TX "$(send "$BASE" "$VAULT" 'approve(address,uint256)' "$EXIT" "$(cast max-uint)")"
fi
