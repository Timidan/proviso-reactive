# Proviso Reactive

Pulls your deposit out of a Morpho vault when its curator queues a change you never agreed to, before the change can take effect, with nothing of yours running.

## The problem

A Morpho Vault V2 curator decides what your deposit is lent against. Riskier changes have to wait in a queue, usually 3 to 7 days, before they can take effect:
- a cap on a new collateral;
- a new adapter that lends somewhere else;
- a shorter wait.

During that wait, a depositor's only real option is to leave.

That happens. On 2 Nov 2026 the curator of К3 cbMaxxxing USDC on Base queued 5,000,000 USDC caps for AERO and VVV in a vault whose description promised Coinbase-issued wrappers. Both took effect on 5 Nov. A depositor who wanted out had three days and had to be watching. On 10 Nov the curator of Gauntlet USDC Frontier on Base, with $4.8M deposited, queued caps for PAXG, a collateral it had never lent against; the change could take effect from 13 Nov.

## How it works

```
Base, Ethereum, …                         Reactive Network
─────────────────                         ────────────────
ProvisoFactory.register(vault) ──Registered──▶ ProvisoWatcher starts listening to that vault
vault.submit(change)           ──Submit──────▶ ProvisoWatcher reads the change
ProvisoExit.onChange(change)   ◀──callback──── one callback per registered exit
  └ against your policy: leave it, or redeem your shares to your wallet
```

- **ProvisoFactory** ([src/ProvisoFactory.sol](src/ProvisoFactory.sol)), one per chain.
  - You register a vault and send a little ETH. It creates your own ProvisoExit, and the ETH pays for that exit's callbacks.
  - It only accepts vaults that Morpho's own factory confirms with `isVaultV2`. Anything else could emit fake changes to drain the watcher.
  - Each registration must bring a minimum of ETH, so nobody can cheaply register empty exits that the watcher then loops over. The deployed testnet factories predate this check.
- **ProvisoWatcher** ([src/ProvisoWatcher.sol](src/ProvisoWatcher.sol)) runs on Reactive Network.
  - One watcher serves every factory on every chain. When a factory emits `Registered`, the watcher subscribes to that vault's `Submit` event, filtered on the four selectors it reads. When the last exit on a vault closes, it unsubscribes.
  - It decodes each queued change and sends it to every exit registered on that vault:
    - **Collateral:** a cap increase on `abi.encode("collateralToken", token)`.
    - **Adapter:** `addAdapter(adapter)`.
    - **Shorter wait:** `decreaseTimelock` on cap increases or on `addAdapter`.
- **ProvisoExit** ([src/ProvisoExit.sol](src/ProvisoExit.sol)), yours.
  - It holds your policy: the collateral tokens and adapters you approve, which changes trigger an exit, and the largest penalty you'll pay.
  - When a change passes your policy, it logs `Allowed` and does nothing.
  - Otherwise it redeems all your shares to your own wallet. If the vault can't pay that out, it takes what it can:
    1. Idle cash, and the free cash in the vault's liquidity market, with no penalty.
    2. The rest from the vault's other Morpho markets with `forceDeallocate`, at the vault's penalty, if that penalty is no higher than your maximum.
    3. It withdraws what is now available, and logs `Exited` with what it took, the penalty, the time the change takes effect and the time you left.
  - It only accepts callbacks from your watcher, through Reactive's callback proxy, and only ever sends assets to you. You approve it to spend your vault shares; it never holds them.

## Testnet runs

One watcher on Reactive Lasna serves factories on Base Sepolia and Ethereum Sepolia. The vaults are created with Morpho's own Vault V2 factories and use test tokens. Every vault has the 3-day wait Steakhouse High Yield USDC has on Base.

| Contract | Chain | Address |
|---|---|---|
| ProvisoWatcher | Reactive Lasna | [`0x9E3ebFf3A9cA30e9896FE887e9aa986C13adED10`](https://lasna.reactscan.net/address/0x9E3ebFf3A9cA30e9896FE887e9aa986C13adED10) |
| ProvisoFactory | Base Sepolia | [`0x06bb4cDfE5B8DE7Faa68b60faC93f0eAe060D451`](https://sepolia.basescan.org/address/0x06bb4cDfE5B8DE7Faa68b60faC93f0eAe060D451) |
| ProvisoFactory | Ethereum Sepolia | [`0x5c4a2357bC72A3f554aE80BDcA45dDE0De8cf901`](https://sepolia.etherscan.io/address/0x5c4a2357bC72A3f554aE80BDcA45dDE0De8cf901) |
| Lent-out Vault V2 | Base Sepolia | [`0x07f49b94543e974773Dab16851f76a8815Fc1306`](https://sepolia.basescan.org/address/0x07f49b94543e974773Dab16851f76a8815Fc1306) |
| Idle Vault V2 | Ethereum Sepolia | [`0xF60a6C0eFFf243415449c38C98f072B7Ac43076a`](https://sepolia.etherscan.io/address/0xF60a6C0eFFf243415449c38C98f072B7Ac43076a) |

### 1. Unapproved collateral, vault's cash lent out (Base Sepolia)

The vault holds 100 tUSDC:
- 30 is in market A, the market withdrawals go through, and a borrower has taken all of it;
- 70 is in market B;
- the vault charges a 1% penalty to move cash out of a market early.

A plain redeem can't pay. The exit moved 69.93 out of market B at the 1% penalty and withdrew it, 3 days before the cap could take effect. The 30 that is borrowed stays, as it would for anyone.

| Step | Chain | Transaction |
|---|---|---|
| Owner registers | Base Sepolia | [`0x5f1dee98…fdb08`](https://sepolia.basescan.org/tx/0x5f1dee9887e6a57d6c7ab009d2db942623413e8fddd28b782122a8e8db7fdb08) |
| Watcher subscribes to the vault | Lasna | [`0xd27c01bb…ad1e5`](https://lasna.reactscan.net/tx/0xd27c01bb3725cb461cdbfabc3e2ebbd4d8f9a12b29505854846d0e6d89ead1e5) |
| Curator queues an unapproved collateral | Base Sepolia | [`0xa64fe128…7cfd1c`](https://sepolia.basescan.org/tx/0xa64fe128c5a330e876e10a408089b4982fafe610cebabff316ce3e9d077cfd1c) |
| Watcher sends the callback | Lasna | [`0x1593561e…724c78`](https://lasna.reactscan.net/tx/0x1593561e1eb1de20fff73be0afa893256b6a2b0267564d59f3051aed42724c78) |
| Exit takes 69.93 at the penalty (`Exited`) | Base Sepolia | [`0x307ebec9…74395d`](https://sepolia.basescan.org/tx/0x307ebec92ff4faed9550af12e47be9c23300c607c87191d7353717ef0274395d) |

### 2. Unapproved adapter, second chain (Ethereum Sepolia)

The same watcher picked up a registration on Ethereum Sepolia. The curator queued a new adapter, and all 100 tUSDC came back with no penalty, 3 days early.

| Step | Chain | Transaction |
|---|---|---|
| Owner registers | Ethereum Sepolia | [`0x4619d5df…837db7`](https://sepolia.etherscan.io/tx/0x4619d5df65f05a597d9e0d3e31efa2dcaa91b32848cb62cf6551850ef4837db7) |
| Watcher subscribes to the vault | Lasna | [`0x7a0bf4ef…410c1f`](https://lasna.reactscan.net/tx/0x7a0bf4effe96c33c714f57186d49757826b8aea665408693d9deb97dae410c1f) |
| Curator queues an adapter | Ethereum Sepolia | [`0x45f419b6…a7c0d2`](https://sepolia.etherscan.io/tx/0x45f419b678279fd0b5956b91f8167017e88eb37405371b78d8c8a02a47a7c0d2) |
| Watcher sends the callback | Lasna | [`0x5d8a4aae…6d1168`](https://lasna.reactscan.net/tx/0x5d8a4aae51c369303347fead3414e74f6e73856f18facc9011c1dcae3d6d1168) |
| Exit redeems all 100 (`Exited`) | Ethereum Sepolia | [`0xae46cc33…c16e2e`](https://sepolia.etherscan.io/tx/0xae46cc3323feb2281b976c42df00511b83e000395cdc173cb41474884ec16e2e) |

### 3. Closing, then a shorter wait (Base Sepolia)

This run used the same lent-out vault:
1. The owner closed the first exit, and the watcher unsubscribed from the vault.
2. The owner deposited 50 more, which went to market A.
3. The owner registered again.
4. The curator queued a shorter wait on cap increases, from 3 days to 1.

The exit took market A's free 50 with no penalty, paid the penalty only on market B's remaining 0.07, and withdrew 50.02.

| Step | Chain | Transaction |
|---|---|---|
| Owner closes the first exit | Base Sepolia | [`0x8e45f4a5…6707bc`](https://sepolia.basescan.org/tx/0x8e45f4a5e25cabfb5b958a521145e6c97cf973ef3e437b7fb0259c88a56707bc) |
| Watcher drops it and unsubscribes | Lasna | [`0xd32ed5c2…1c0ca3`](https://lasna.reactscan.net/tx/0xd32ed5c2d6ea131f6f0653ca65971f24481a7e63ea35614fc9aa377b9a1c0ca3) |
| Owner registers again | Base Sepolia | [`0xed5a6f63…a7301d`](https://sepolia.basescan.org/tx/0xed5a6f63bf8a7abfd3dd2fda8b4a835d94d446b0acea5ecbc3e69ed823a7301d) |
| Watcher subscribes again | Lasna | [`0x33f5ab8d…04b62c`](https://lasna.reactscan.net/tx/0x33f5ab8dbb9233692ce7ebd3360f0a94bbb92a4ce339bf2d04fd5200ea04b62c) |
| Curator queues a shorter wait | Base Sepolia | [`0xb1e5a92e…a3e575`](https://sepolia.basescan.org/tx/0xb1e5a92ee128d86244549a58e988b73312705d94f94ab7a007da495274a3e575) |
| Watcher sends the callback | Lasna | [`0x735cf25f…064443`](https://lasna.reactscan.net/tx/0x735cf25f53bf225f6fdbccaa0858ed364b09e1652e348c2e8191b37d9f064443) |
| Exit takes 50.02 (`Exited`) | Base Sepolia | [`0xc59b7a56…4c5a08`](https://sepolia.basescan.org/tx/0xc59b7a561295d82048747e172375cd699eca74c835d5a77ca3d559ce5e4c5a08) |

### 4. Registered through the page (Base Sepolia)

The vault from the first version's run was registered and approved through the page in [web/](web/). Its first exit attempt went to an older exit from that first version, which still had approval on the vault and acted first ([`0xbcc08412…6d35`](https://sepolia.basescan.org/tx/0xbcc084121c9a323e1a1da39b59eb7afa434db8978b7bebd6a9eb7d235b546d35)); the new exit found nothing left and did nothing. After that approval was revoked and 100 tUSDC deposited again, a second unapproved collateral took the deposit out through the new exit.

| Step | Chain | Transaction |
|---|---|---|
| Owner registers through the page | Base Sepolia | [`0xf4165c47…07ae8d`](https://sepolia.basescan.org/tx/0xf4165c473289225a7e556d979559db6277f369723680abb35bc6358c8907ae8d) |
| Watcher subscribes to the vault | Lasna | [`0x1bf68c6b…6e85bc`](https://lasna.reactscan.net/tx/0x1bf68c6b7cd1a13ab8f17c5ef600d32edb47fe421ed423fcb38ba16a5b6e85bc) |
| Curator queues an unapproved collateral | Base Sepolia | [`0x90cd384e…67d48c6`](https://sepolia.basescan.org/tx/0x90cd384e42ac5cccf9783c70f203f92700d126ff2d3e879d8019b7ec867d48c6) |
| Watcher sends the callback | Lasna | [`0x56e7b4f9…447b69`](https://lasna.reactscan.net/tx/0x56e7b4f92a63732916e1139b6083f215c4f3ed6f10b6a7dc50653c8796447b69) |
| Exit redeems all 100 (`Exited`) | Base Sepolia | [`0x5494cd6f…84edd`](https://sepolia.basescan.org/tx/0x5494cd6fb44d18ec6c201a24427aa4a59344d848acbed2b6c59d5e002ff84edd) |

**Which code is deployed.** Every contract is verified on Sourcify, built from the commit it was deployed from:

| Commit | Contracts | Runs |
|---|---|---|
| `49fb0aa` | [watcher](https://repo.sourcify.dev/5318007/0x9E3ebFf3A9cA30e9896FE887e9aa986C13adED10), [Ethereum Sepolia factory](https://repo.sourcify.dev/11155111/0x5c4a2357bC72A3f554aE80BDcA45dDE0De8cf901) and [its exit](https://repo.sourcify.dev/11155111/0x6B5f18C6fD81397202Dc6e02e33ae307f0DDc77B), [first Base Sepolia factory](https://repo.sourcify.dev/84532/0xC889a128D62fAb8F6a6d0fCC3cc64aA3873102Fe) and [its exit](https://repo.sourcify.dev/84532/0xa8AEAE1f7EAC79515e1fcD807dD831079F27e5a4) | 1, 2 |
| `6bb9aba` | [current Base Sepolia factory](https://repo.sourcify.dev/84532/0x06bb4cDfE5B8DE7Faa68b60faC93f0eAe060D451), [run 3's exit](https://repo.sourcify.dev/84532/0x17c575978f1bdf0AAc899fAFF4583EF210FAB311), [run 4's exit](https://repo.sourcify.dev/84532/0xbb9E7F3A2610af574f94FC4A3b6f13e85805c6D9) | 3, 4 |

- `49fb0aa` paid the penalty on the liquidity market's free cash too; run 1 had none, so it wasn't affected. `6bb9aba` fixed that.
- The source in this repo adds three things after `6bb9aba`: the 3,000,000 gas limit, skipping markets that can't be read, and the minimum funding. They are covered by the tests below, not by a deployment.

Every address and hash is in [deployments/testnet.env](deployments/testnet.env). The first, single-vault version and its run are in commit `68d0f75` and [deployments/testnet-v1.env](deployments/testnet-v1.env).

## The page

[web/](web/) is a static page with no build step, live at **https://proviso-reactive.vercel.app**:
- **Three tables, with no wallet needed:**
  - **Exits:** every exit's result, what it paid out, any penalty, and how far ahead of the change the deposit left.
  - **Queued now:** changes Proviso reads that the curator has not applied yet.
  - **Watching:** each exit's policy and its ETH for callbacks, and whether the watcher on Reactive is serving it.
- **Look:** it shares the original [Proviso](https://proviso.timidan.xyz)'s header, type, colours and tables.
- **Protect a deposit.** Connect a wallet and enter a vault. The page:
  - fills the approved list with the collateral the vault lends against now and its adapters;
  - warns about changes already queued, which an exit registered now will not see;
  - registers and approves in two wallet confirmations.

Serve the folder with any static server, for example `python3 -m http.server --directory web`. [web/viem.js](web/viem.js) is viem 2.21.55 bundled with esbuild, so the page loads one file instead of hundreds of modules from a CDN. Addresses are in [web/config.js](web/config.js).

## Run it

You need [Foundry](https://getfoundry.sh) and `jq`.

```bash
git clone --recursive https://github.com/Timidan/proviso-reactive && cd proviso-reactive
forge test
```

The tests fork Base and Base Sepolia through their public RPCs, which sometimes drop requests. To use others, set `BASE_RPC` and `BASE_SEPOLIA_RPC`.

The tests fork Base Sepolia and use Morpho's live Vault V2 factory, market adapter factory and Morpho Blue:
- **Full path:** the factory, the watcher and the exit, fed the real `Submit` log from К3's 2 Nov AERO cap on Base. It checks three things:
  - the owner gets the deposit back;
  - the matching relative-cap callback does nothing;
  - a callback from anyone but the watcher is refused.
- **Decoding:** the decoder against `Submit` logs emitted by Morpho's deployed vault code, for each trigger and for a cap Proviso ignores.
- **The real vault:** a Base mainnet fork of Steakhouse High Yield USDC with a 1,000 USDC deposit. It checks the plain redeem, and a penalty exit through the vault's real markets with the redeem forced to fail.
- **Cash lent out:** runs 1 and 3 above, on the vault from [test/LentOutVault.sol](test/LentOutVault.sol), the same code that deployed them. It also checks that an owner whose maximum penalty is below the vault's keeps the deposit where it is.

To deploy your own, fund a key on Base Sepolia, Ethereum Sepolia and Lasna. Lasna's REACT comes from sending Base Sepolia ETH to Reactive's faucet at `0x2afaFD298b23b62760711756088F75B7409f5967`; 1 ETH buys 100 REACT. The watcher starts with 0.5 REACT (`WATCHER_FUNDING`), enough for about 30 events at the cost measured here; send it more REACT at any time. Then:

```bash
echo PRIVATE_KEY=0x... > .env
./script/deploy.sh                                   # watcher, both factories, a vault on each chain, registered
./script/queue.sh <vault> collateral <token>         # queue changes as the curator
./script/queue.sh <vault> adapter <address>
./script/queue.sh <vault> wait
```

## Costs

Each owner pays for their own exit:
- **Registering:** deploys your ProvisoExit on the vault's chain.
- **Callbacks:** paid from the ETH you send to the exit. `coverDebt()` settles any shortfall, and `withdrawEth` returns what's left.
- **The watcher:** pays REACT on Reactive Network for each event it handles. It only sees registrations and the four kinds of queued change on registered vaults.

## Limits

- **Testnet only.** Nothing is deployed on mainnet. Reactive doesn't mix testnet and mainnet chains, so the testnet watcher can't watch Base mainnet vaults. The exit's behaviour on a real vault is tested on a Base mainnet fork of Steakhouse High Yield USDC (see [Run it](#run-it)). A mainnet deployment is the same three contracts with Base's callback proxy `0xCc780DdE33f56f55dE778D42c930959374a4a068`, Morpho's Base Vault V2 factory `0x4501125508079A99ebBebCE205DeC9593C2b5857`, and REACT on Reactive mainnet for the watcher.
- **No waiting period, no head start.** If a vault has no wait on a change, the exit happens just after it rather than before.
- **Borrowed cash stays.** It can't be taken out by anyone, so a partial exit leaves it in the vault.
- **Market adapters only.** Only Morpho market adapters are pulled from at a penalty. Money behind other kinds of adapter is reached only through the vault's own redeem.
- **Gas limit.** The callback carries 3,000,000 gas. On Steakhouse High Yield USDC, which has 22 markets, a redeem used about 660,000 and a penalty exit about 1,900,000. A vault with many more markets may need more. The testnet watcher above was deployed with a 1,000,000 limit, enough for its two-market vaults.
- **Only changes queued after you register.** Anything already in the queue when you register is never seen.
- **You leave immediately.** The curator might still withdraw the change. Re-depositing is up to you.
- **Vault V2 only.** Older MetaMorpho (V1) vaults announce a new cap with a market id, not the collateral token.
