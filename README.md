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
  - Each registration must bring a minimum of ETH, so nobody can cheaply register empty exits that the watcher then loops over.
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

One watcher on Reactive Lasna serves factories on Base Sepolia and Ethereum Sepolia. Everything below was deployed from commit `a3823e2`, and every Proviso contract is verified on Sourcify. The vaults are created with Morpho's own Vault V2 factories and use test tokens. Each has the 3-day wait Steakhouse High Yield USDC has on Base.

| Contract | Chain | Address | Source |
|---|---|---|---|
| ProvisoWatcher | Reactive Lasna | [`0xfDdDa7D2…173c`](https://lasna.reactscan.net/address/0xfDdDa7D2a52127443D02812b7A8680f052f1173c) | [Sourcify](https://repo.sourcify.dev/5318007/0xfDdDa7D2a52127443D02812b7A8680f052f1173c) |
| ProvisoFactory | Base Sepolia | [`0x98fFbaA2…3b77`](https://sepolia.basescan.org/address/0x98fFbaA2edD8F123986bDe968e8B4E5879733b77) | [Sourcify](https://repo.sourcify.dev/84532/0x98fFbaA2edD8F123986bDe968e8B4E5879733b77) |
| ProvisoFactory | Ethereum Sepolia | [`0x0c26d1b9…B503`](https://sepolia.etherscan.io/address/0x0c26d1b94621cd8e3965A01F77dcD684E038B503) | [Sourcify](https://repo.sourcify.dev/11155111/0x0c26d1b94621cd8e3965A01F77dcD684E038B503) |
| ProvisoExit, run 1 | Base Sepolia | [`0xc65D816B…1261`](https://sepolia.basescan.org/address/0xc65D816B319A24dc394275CCe6E5DfF7b72d1261) | [Sourcify](https://repo.sourcify.dev/84532/0xc65D816B319A24dc394275CCe6E5DfF7b72d1261) |
| ProvisoExit, run 2 | Ethereum Sepolia | [`0x06Fe7361…deCC`](https://sepolia.etherscan.io/address/0x06Fe7361371506D2718FfA3Ba829f274ab60deCC) | [Sourcify](https://repo.sourcify.dev/11155111/0x06Fe7361371506D2718FfA3Ba829f274ab60deCC) |
| ProvisoExit, run 3 | Base Sepolia | [`0xD782c5c7…68a5`](https://sepolia.basescan.org/address/0xD782c5c7363f258A40ddE55a9323fF36a94368a5) | [Sourcify](https://repo.sourcify.dev/84532/0xD782c5c7363f258A40ddE55a9323fF36a94368a5) |
| Lent-out test vault | Base Sepolia | [`0x0e8564A0…9303`](https://sepolia.basescan.org/address/0x0e8564A0898837d793871d062d83782d21cE9303) | Morpho |
| Idle test vault | Ethereum Sepolia | [`0x52f9B9e9…Fce1`](https://sepolia.etherscan.io/address/0x52f9B9e9eBEc1fBAEC97A79cBEaD385728a4Fce1) | Morpho |

### 1. Unapproved collateral, vault's cash lent out (Base Sepolia)

The vault holds 100 tUSDC:
- 30 is in market A, the market withdrawals go through, and a borrower has taken all of it;
- 70 is in market B;
- the vault charges a 1% penalty to move cash out of a market early.

A plain redeem can't pay. The exit moved 69.93 out of market B at the 1% penalty and withdrew it, 3 days before the cap could take effect. The 30 that is borrowed stays, as it would for anyone.

| Step | Chain | Transaction |
|---|---|---|
| Owner registers | Base Sepolia | [`0xcdf1574c…0068d3`](https://sepolia.basescan.org/tx/0xcdf1574c42739e05110ebfaea8d89c608798f2128d3073c51a713b4a860068d3) |
| Watcher subscribes to the vault | Lasna | [`0x9827cbd1…6dafaba7`](https://lasna.reactscan.net/tx/0x9827cbd1849150d3b372b686771bb1e2f4317129e88de9b07677b0dd6dafaba7) |
| Curator queues an unapproved collateral | Base Sepolia | [`0xa713e375…b3bac0f`](https://sepolia.basescan.org/tx/0xa713e375454e152235fa7818c81414fa39739a9171b169b14fd594b3fb3bac0f) |
| Watcher sends the callback | Lasna | [`0x22a70d31…d36f5d`](https://lasna.reactscan.net/tx/0x22a70d319a460d921374516cdf44ff8f130f7e6ab5c3bd15c322b2c252d36f5d) |
| Exit takes 69.93 at the penalty (`Exited`) | Base Sepolia | [`0xa86476fc…4300f71`](https://sepolia.basescan.org/tx/0xa86476fc352dc8c87d35e222cf0a00e88a2b81310d277f6f8be2ad054d300f71) |

### 2. Unapproved adapter, second chain (Ethereum Sepolia)

The same watcher picked up a registration on Ethereum Sepolia. The curator queued a new adapter, and all 100 tUSDC came back with no penalty, 3 days early.

| Step | Chain | Transaction |
|---|---|---|
| Owner registers | Ethereum Sepolia | [`0x8b39d088…6e5addb`](https://sepolia.etherscan.io/tx/0x8b39d088d50e15bb8a3d9de0826df22cd77125e732377386a5d2179f46e5addb) |
| Watcher subscribes to the vault | Lasna | [`0x38293bc4…66c4c5b`](https://lasna.reactscan.net/tx/0x38293bc45223f9e65830a67cdfa8cd5a18883e0b477fe7dd647a15d100ff4c5b) |
| Curator queues an adapter | Ethereum Sepolia | [`0xaf1c75bf…7f1a3`](https://sepolia.etherscan.io/tx/0xaf1c75bf83f7e9c80b46c8071e323c8c86180196fabbe8f1ea8131cfc007f1a3) |
| Watcher sends the callback | Lasna | [`0xdacd74f1…9ec35`](https://lasna.reactscan.net/tx/0xdacd74f18ff47a792c72865e0619ecd21d3f9915b48ca876f94d839aab09ec35) |
| Exit redeems all 100 (`Exited`) | Ethereum Sepolia | [`0x153a53d9…9401bb`](https://sepolia.etherscan.io/tx/0x153a53d95acec4ceadabdda2587513fe6baf075742c3307fe53476c6ee9401bb) |

### 3. Closing, registering through the page, then a shorter wait (Base Sepolia)

This run used the same lent-out vault:
1. The owner closed the first exit, and the watcher unsubscribed from the vault.
2. The owner deposited 50 more, which went to market A.
3. The owner registered again through the page in [web/](web/), which also approved the new exit to spend the shares.
4. The curator queued a shorter wait on cap increases, from 3 days to 1.

The exit took market A's free 50 with no penalty, paid the penalty only on market B's remaining 0.07, and withdrew 50.02.

| Step | Chain | Transaction |
|---|---|---|
| Owner closes the first exit | Base Sepolia | [`0x1b3c1e6b…cfc37e`](https://sepolia.basescan.org/tx/0x1b3c1e6bdf9913c36b6edbc9156da3f0d9aaad458219181f769fd6ce14cfc37e) |
| Watcher drops it and unsubscribes | Lasna | [`0xc9ec9b22…0963c9`](https://lasna.reactscan.net/tx/0xc9ec9b226209de1bb145066ab268d0e0ef7eb1e34ec66cdfc86f5602bc0963c9) |
| Owner registers through the page | Base Sepolia | [`0x0ae8cbf5…3bd630`](https://sepolia.basescan.org/tx/0x0ae8cbf5ee4ee42cb471c74eb14aa0f7d7b87fc6e9d6f7dee3b20be8bf3bd630) |
| Watcher subscribes again | Lasna | [`0x47485050…66c62c`](https://lasna.reactscan.net/tx/0x474850505fc317f3458f787409d60de4cee1c235975bea99003c839f4966c62c) |
| Curator queues a shorter wait | Base Sepolia | [`0x31742a75…80542f`](https://sepolia.basescan.org/tx/0x31742a7598bc22f610f61b9a533cae499238e67f82d9e0e4f0df3e07ff80542f) |
| Watcher sends the callback | Lasna | [`0xeb132637…2a2653`](https://lasna.reactscan.net/tx/0xeb1326378f93d2507ed9c0f46422f37031f059e32f24ecf8574b41e3d55a2653) |
| Exit takes 50.02 (`Exited`) | Base Sepolia | [`0x8847bb67…8cc9bd7`](https://sepolia.basescan.org/tx/0x8847bb67a492cb407fdc27a71c0de37b96f3ebf070eecfa1a1b311e668cc9bd7) |

Every address and hash is in [deployments/testnet.env](deployments/testnet.env).

### Earlier deployments

The same runs were first made on two older deployments. Their contracts are verified on Sourcify from the commits they were built from, and their exits are now closed.
- **Commit `68d0f75`:** the first, single-vault version. See [deployments/testnet-v1.env](deployments/testnet-v1.env).
- **Commits `49fb0aa` and `6bb9aba`:** the same three runs, plus a page registration that raced an exit left over from the first version. See [deployments/testnet-v2.env](deployments/testnet-v2.env).
  - `49fb0aa`'s exit also paid the penalty on the liquidity market's free cash. `6bb9aba` fixed that.
  - Its watcher carried 1,000,000 gas per callback, against 3,000,000 now.

## The page

[web/](web/) is a static page with no build step, live at **https://proviso-reactive.vercel.app**:
- **Three tables, with no wallet needed:**
  - **Exits:** every exit's result, what it paid out, any penalty, and how far ahead of the change the deposit left.
  - **Queued now:** on vaults with an open exit, changes Proviso reads that the curator has not applied yet.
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

The tests fork Base Sepolia and Base, and use Morpho's live contracts. They reach both through public RPCs, which sometimes drop requests; to use others, set `BASE_SEPOLIA_RPC` and `BASE_RPC`.
- **Full path:** the factory, the watcher and the exit, fed the real `Submit` log from К3's 2 Nov AERO cap on Base. It checks three things:
  - the owner gets the deposit back;
  - the matching relative-cap callback does nothing;
  - a callback from anyone but the watcher is refused.
- **Decoding:** the decoder against `Submit` logs emitted by Morpho's deployed vault code, for each trigger and for a cap Proviso ignores.
- **The real vault:** a Base mainnet fork of Steakhouse High Yield USDC with a 1,000 USDC deposit. It checks the plain redeem, and a penalty exit through the vault's real markets with the redeem forced to fail.
- **Cash lent out:** runs 1 and 3 above, on the vault from [test/LentOutVault.sol](test/LentOutVault.sol), the same code that deployed them. It also checks that an owner whose maximum penalty is below the vault's keeps the deposit where it is.

To deploy your own, fund a key on Base Sepolia, Ethereum Sepolia and Lasna. Lasna's REACT comes from sending Base Sepolia ETH to Reactive's faucet at `0x2afaFD298b23b62760711756088F75B7409f5967`; 1 ETH buys 100 REACT. The watcher starts with 0.5 REACT (`WATCHER_FUNDING`), enough for about 35 events at the 0.013 REACT measured per event (see [Costs](#costs)); send it more REACT at any time. Then:

```bash
echo PRIVATE_KEY=0x... > .env
DEPLOYMENTS=deployments/mine.env ./script/deploy.sh  # watcher, both factories, a vault on each chain, registered
./script/queue.sh <vault> collateral <token>         # queue changes as the curator
./script/queue.sh <vault> adapter <address>
./script/queue.sh <vault> wait
```

## Costs

Each owner pays for their own exit:
- **Registering:** deploys your ProvisoExit on the vault's chain.
- **Callbacks:** paid from the ETH you send to the exit. `coverDebt()` settles any shortfall, and `withdrawEth` returns what's left.
- **The watcher:** pays REACT on Reactive Network for each event it handles. It only sees registrations and the four kinds of queued change on registered vaults.

Measured on the runs above:

| What | Gas | Cost |
|---|---|---|
| Watcher handles one queued change | | about 0.013 lREACT on each of the three runs |
| Penalty exit callback, Base Sepolia | 526,409 | 0.0000038 ETH from the exit, about 1.2 times gas at the chain's gas price |
| Shorter-wait exit callback, Base Sepolia | 601,035 | 0.0000045 ETH |
| Adapter exit callback, Ethereum Sepolia | 238,069 | 0.0000000000082 ETH, at Sepolia's 21-wei gas price |

## Limits

- **Testnet only.** Nothing is deployed on mainnet. Reactive doesn't mix testnet and mainnet chains, so the testnet watcher can't watch Base mainnet vaults. The exit's behaviour on a real vault is tested on a Base mainnet fork of Steakhouse High Yield USDC (see [Run it](#run-it)). A mainnet deployment is the same three contracts with Base's callback proxy `0xCc780DdE33f56f55dE778D42c930959374a4a068`, Morpho's Base Vault V2 factory `0x4501125508079A99ebBebCE205DeC9593C2b5857`, and REACT on Reactive mainnet for the watcher.
- **No waiting period, no head start.** If a vault has no wait on a change, the exit happens just after it rather than before.
- **Borrowed cash stays.** It can't be taken out by anyone, so a partial exit leaves it in the vault.
- **Market adapters only.** Only Morpho market adapters are pulled from at a penalty. Money behind other kinds of adapter is reached only through the vault's own redeem.
- **Gas limit.** The callback carries 3,000,000 gas. On Steakhouse High Yield USDC, which has 22 markets, a redeem used about 660,000 and a penalty exit about 1,900,000. A vault with many more markets may need more. On the two-market test vault, the penalty exit used 526,409 and the shorter-wait exit 601,035.
- **Only changes queued after you register.** Anything already in the queue when you register is never seen.
- **You leave immediately.** The curator might still withdraw the change. Re-depositing is up to you.
- **Vault V2 only.** Older MetaMorpho (V1) vaults announce a new cap with a market id, not the collateral token.
