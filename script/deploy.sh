#!/usr/bin/env bash
# Testnet deployment: one watcher on Reactive Lasna serving a ProvisoFactory on Base Sepolia and one on Ethereum Sepolia,
# a lent-out vault registered on Base Sepolia and an idle vault registered on Ethereum Sepolia.
# Needs PRIVATE_KEY in .env, funded on Base Sepolia, Ethereum Sepolia and Lasna. Idempotent: records each step in
# $DEPLOYMENTS (default deployments/testnet.env, which holds this repo's own deployment) and skips steps already there.
set -euo pipefail
cd "$(dirname "$0")/.."
source .env
export PRIVATE_KEY
BASE=${BASE_SEPOLIA_RPC:-https://sepolia.base.org}
ETH=${ETH_RPC:-https://sepolia.gateway.tenderly.co}
LASNA=${LASNA_RPC:-https://lasna-rpc.rnk.dev/}
ME=$(cast wallet address "$PRIVATE_KEY")
OUT=${DEPLOYMENTS:-deployments/testnet.env}
touch "$OUT"; source "$OUT"
save() { [ -n "$2" ] || { echo "$1: empty, stopping" >&2; exit 1; }; echo "$1=$2" >> "$OUT"; export "$1=$2"; echo "$1=$2"; }
send() { local rpc=$1 h; shift; h=$(cast send --json --rpc-url "$rpc" --private-key "$PRIVATE_KEY" "$@" | jq -r 'select(.status == "0x1") | .transactionHash'); [ -n "$h" ] && echo "$h"; }
# --constructor-args takes every argument after it, so it goes last.
create() { local rpc=$1 c=$2 a; shift 2; a=$(forge create --json --rpc-url "$rpc" --private-key "$PRIVATE_KEY" --broadcast "$c" "$@" | jq -r .deployedTo); [ -n "$a" ] && [ "$a" != null ] && echo "$a"; }
# register <rpc> <factory> <vault> <approved list> <max penalty> <eth>: creates the owner's exit and approves it.
register() {
  send "$1" "$2" 'register(address,address[],uint8,uint256)' "$3" "$4" 7 "$5" --value "$6" >/dev/null
  local exit; exit=$(cast call --rpc-url "$1" "$2" 'exitOf(address,address)(address)' "$ME" "$3")
  send "$1" "$3" 'approve(address,uint256)' "$exit" "$(cast max-uint)" >/dev/null
  echo "$exit"
}

if [ -z "${WATCHER:-}" ]; then save WATCHER "$(create "$LASNA" src/ProvisoWatcher.sol:ProvisoWatcher --value "${WATCHER_FUNDING:-0.5ether}")"; fi
if [ -z "${BASE_FACTORY:-}" ]; then
  save BASE_FACTORY "$(create "$BASE" src/ProvisoFactory.sol:ProvisoFactory --constructor-args 0xE3a2CEbca662d99D0F279aF13a6bb8c9825D2ea0 0x476F44b11F5C942c58f4c8E3d0300E5710743585 "$WATCHER" 1000000000000000)"
fi
if [ -z "${SET_BASE_FACTORY_TX:-}" ]; then
  save SET_BASE_FACTORY_TX "$(send "$LASNA" "$WATCHER" 'setFactory(uint256,address)' 84532 "$BASE_FACTORY")"
fi
if [ -z "${LENT_VAULT:-}" ]; then
  forge script script/LentOut.s.sol --rpc-url "$BASE" --private-key "$PRIVATE_KEY" --broadcast --slow 2>&1 \
    | grep -oE '^ *LENT_[A-Z]+=0x[0-9a-fA-F]{40}' | tr -d ' ' | while IFS='=' read -r k v; do echo "$k=$v" >> "$OUT"; done
  source "$OUT"; [ -n "${LENT_VAULT:-}" ] || { echo "lent-out vault: not deployed" >&2; exit 1; }
fi
if [ -z "${BASE_EXIT:-}" ]; then save BASE_EXIT "$(register "$BASE" "$BASE_FACTORY" "$LENT_VAULT" "[$LENT_WETH,$LENT_CBBTC]" 10000000000000000 0.005ether)"; fi

if [ -z "${ETH_FACTORY:-}" ]; then
  save ETH_FACTORY "$(create "$ETH" src/ProvisoFactory.sol:ProvisoFactory --constructor-args 0xb3fE2D5f8Af90f194B01db546397058Fcebb85D1 0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4 "$WATCHER" 1000000000000000)"
fi
if [ -z "${SET_ETH_FACTORY_TX:-}" ]; then
  save SET_ETH_FACTORY_TX "$(send "$LASNA" "$WATCHER" 'setFactory(uint256,address)' 11155111 "$ETH_FACTORY")"
fi
if [ -z "${ETH_VAULT:-}" ]; then
  [ -n "${ETH_USDC:-}" ] || save ETH_USDC "$(create "$ETH" test/MockToken.sol:MockToken --constructor-args 'Test USD Coin' tUSDC 6)"
  SALT=$(cast keccak "proviso-$(date +%s)")
  VAULT=$(cast call --rpc-url "$ETH" 0xb3fE2D5f8Af90f194B01db546397058Fcebb85D1 'createVaultV2(address,address,bytes32)(address)' "$ME" "$ETH_USDC" "$SALT" --from "$ME")
  send "$ETH" 0xb3fE2D5f8Af90f194B01db546397058Fcebb85D1 'createVaultV2(address,address,bytes32)' "$ME" "$ETH_USDC" "$SALT" >/dev/null
  save ETH_VAULT "$VAULT"
  send "$ETH" "$VAULT" 'setCurator(address)' "$ME" >/dev/null
  # A fresh vault has no waits. Give cap increases and new adapters 3 days, as Steakhouse High Yield USDC has.
  for SIG in 'increaseAbsoluteCap(bytes,uint256)' 'increaseRelativeCap(bytes,uint256)' 'addAdapter(address)'; do
    CALL=$(cast calldata 'increaseTimelock(bytes4,uint256)' "$(cast sig "$SIG")" 259200)
    send "$ETH" "$VAULT" 'submit(bytes)' "$CALL" >/dev/null
    send "$ETH" "$VAULT" "$CALL" >/dev/null
  done
  send "$ETH" "$ETH_USDC" 'mint(address,uint256)' "$ME" 100000000 >/dev/null
  send "$ETH" "$ETH_USDC" 'approve(address,uint256)' "$VAULT" 100000000 >/dev/null
  save ETH_DEPOSIT_TX "$(send "$ETH" "$VAULT" 'deposit(uint256,address)' 100000000 "$ME")"
fi
if [ -z "${ETH_EXIT:-}" ]; then save ETH_EXIT "$(register "$ETH" "$ETH_FACTORY" "$ETH_VAULT" "[]" 0 0.01ether)"; fi
