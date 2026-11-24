# Proviso Reactive

Pulls your deposit out of a Morpho vault when its curator queues lending against collateral you never approved, before the change can take effect, with nothing of yours running.

## The problem

A Morpho Vault V2 curator decides what your deposit is lent against. To let the vault lend against a new collateral, the curator queues a cap increase, and it can take effect after the vault's wait, usually 3 to 7 days. During that wait, a depositor's only real option is to leave.

That happens. On 2 Nov 2026 the curator of К3 cbMaxxxing USDC on Base queued 5,000,000 USDC caps for AERO and VVV in a vault whose description promised Coinbase-issued wrappers. Both took effect on 5 Nov. A depositor who wanted out had three days and had to be watching.

## How it works

You set it up once. Nothing of yours runs afterwards.

1. **ProvisoExit** ([src/ProvisoExit.sol](src/ProvisoExit.sol)) lives on the vault's chain. You deploy it with the vault and the collateral tokens you accept, then approve it to spend your vault shares.
2. **ProvisoWatcher** ([src/ProvisoWatcher.sol](src/ProvisoWatcher.sol)) runs on Reactive Network.
   - It subscribes to the vault's `Submit` event, filtered on the two cap-increase selectors.
   - When a queued cap is a collateral cap (`abi.encode("collateralToken", token)`), it reads the token and the time the change takes effect.
   - It requests a callback to ProvisoExit with that token.
3. ProvisoExit checks the token against your list:
   - **On the list:** it logs `Allowed` and does nothing.
   - **Not on the list:** it redeems all your shares to your own wallet and logs `Exited`, recording the time the cap takes effect and the time you left.

The exit sends assets only to you, and the callback is accepted only from your watcher, through Reactive's callback proxy. If a vault doesn't have enough idle cash to pay you out, the exit logs `ExitFailed` instead of reverting.

```
Base: vault.submit(increaseAbsoluteCap("collateralToken", AERO))
  │  Submit event
  ▼
Reactive: ProvisoWatcher.react() decodes AERO → requestCallback
  │  callback
  ▼
Base: ProvisoExit.onCapQueued(AERO) → not approved → vault.redeem(all, you, you)
```

## Testnet run

This testnet run uses a Morpho Vault V2 created with Morpho's own VaultV2Factory on Base Sepolia, with test tokens. Both cap increases on the vault were given a 3-day wait, the same as Steakhouse High Yield USDC on Base. 100 tUSDC is deposited, and tcbBTC is on the approved list.

| Contract | Chain | Address |
|---|---|---|
| Vault V2 | Base Sepolia | [`0xAD70Dfb26Da2BBE49A97844966105fF53f4Dd43e`](https://sepolia.basescan.org/address/0xAD70Dfb26Da2BBE49A97844966105fF53f4Dd43e) |
| ProvisoWatcher | Reactive Lasna | [`0x5c4a2357bC72A3f554aE80BDcA45dDE0De8cf901`](https://lasna.reactscan.net/address/0x5c4a2357bC72A3f554aE80BDcA45dDE0De8cf901) |
| ProvisoExit | Base Sepolia | [`0x3A7fD6D250dB8c5586C095939E506dcE35d9Dde5`](https://sepolia.basescan.org/address/0x3A7fD6D250dB8c5586C095939E506dcE35d9Dde5) |

**Unapproved collateral: the deposit leaves.** The cap was queued for tAERO. 1 second later, all 100 shares had been redeemed to the owner, 3 days before the cap could take effect.

| Step | Chain | Transaction |
|---|---|---|
| Curator queues tAERO cap | Base Sepolia | [`0x6f2c1a7f…fa26`](https://sepolia.basescan.org/tx/0x6f2c1a7f28154dd7710de0d70559beeea0602b5cfe3a480187bcc0304157fa26) |
| Watcher requests callback | Lasna | [`0x07dd90e9…70e2`](https://lasna.reactscan.net/tx/0x07dd90e9f40a94cfd3a103731d4340a7ac0832c3ee63692f286bd3452e4370e2) |
| Callback redeems to owner (`Exited`) | Base Sepolia | [`0x422da83e…5bb7`](https://sepolia.basescan.org/tx/0x422da83e610cbc4fc3ef9ff946ff81ac23c484811a0a181ab087104ed9345bb7) |

**Approved collateral: nothing moves.**

| Step | Chain | Transaction |
|---|---|---|
| Curator queues tcbBTC cap | Base Sepolia | [`0x7be9bbfc…71acf`](https://sepolia.basescan.org/tx/0x7be9bbfcd66b4842766de77446cafe034fc2c48620ea2a8d693162d7da971acf) |
| Watcher requests callback | Lasna | [`0x57f28bee…251d`](https://lasna.reactscan.net/tx/0x57f28beec69c7e35d52383408f908cbdcb3cd276f9a3c261474c5089b890251d) |
| Callback logs `Allowed` | Base Sepolia | [`0x75e0e3c3…8618`](https://sepolia.basescan.org/tx/0x75e0e3c34d775fdc033abff03263bd6da44f1e8ebb90ee0a5b181a05a43a8618) |

Every address and hash, including the deposit and approvals, is in [deployments/testnet.env](deployments/testnet.env).

## Run it

You need [Foundry](https://getfoundry.sh), `jq`, and a key funded with about 0.1 Base Sepolia ETH.

```bash
git clone --recursive <this repo> && cd proviso-reactive
forge test
```

The test forks Base Sepolia and creates a vault with Morpho's live factory. It then feeds the watcher the real `Submit` log from К3's 2 Nov AERO cap on Base. It checks three things:
- The owner gets their deposit back.
- The matching relative-cap callback does nothing.
- A callback from anyone but the watcher is refused.

To deploy your own testnet loop:

```bash
echo PRIVATE_KEY=0x... > .env
./script/loop.sh          # test REACT from the faucet, a vault, a deposit, the watcher and the exit contract
./script/queue.sh CBBTC   # approved: the callback logs Allowed
./script/queue.sh AERO    # not approved: the callback redeems your shares
```

## Costs

You pay for it, in two currencies:
- **Watcher (REACT):** the watcher holds REACT on Reactive Network to pay for each event it handles. It only sees cap-increase submissions on one vault, so that's a few a month at most.
- **Exit contract (ETH):** it holds a little ETH on the vault's chain to pay for callbacks. `coverDebt()` settles any shortfall from its balance.

## Limits

- **One vault, one owner per pair.** Watching two vaults means deploying a second pair.
- **No waiting period, no head start.** If a vault sets no wait on cap increases, the exit happens just after the change rather than before it.
- **Cash needed to exit.** If the vault's idle cash and liquidity adapter can't cover the redeem, the exit logs `ExitFailed`. `forceDeallocate` could still get you out, at the vault's penalty, but this doesn't call it.
- **You leave immediately.** The curator might still revoke the change. Re-depositing is up to you.
- **Vault V2 only.** Older MetaMorpho (V1) vaults announce a new cap with a market id, not the collateral token.
