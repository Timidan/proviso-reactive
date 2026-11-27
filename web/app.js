// viem 2.21.55, bundled to one file with esbuild (see README).
import {
  createPublicClient, createWalletClient, custom, http, fallback, defineChain, parseAbi, decodeAbiParameters,
  formatUnits, parseEther, getAddress, isAddress, maxUint256, toFunctionSelector,
} from './viem.js';
import { NETWORKS } from './config.js';
import { deliveryStatus, KIND, triggerWords } from './delivery-status.mjs';

const net = NETWORKS.testnet;
const SEL = {
  abs: toFunctionSelector('increaseAbsoluteCap(bytes,uint256)'),
  rel: toFunctionSelector('increaseRelativeCap(bytes,uint256)'),
  adapter: toFunctionSelector('addAdapter(address)'),
  wait: toFunctionSelector('decreaseTimelock(bytes4,uint256)'),
};

const factoryAbi = parseAbi([
  'event Registered(address indexed owner, address indexed vault, address exit)',
  'event Closed(address indexed owner, address indexed vault, address exit)',
  'function register(address vault, address[] approved, uint8 triggers, uint256 maxPenalty) payable returns (address)',
  'function exitOf(address owner, address vault) view returns (address)',
]);
const exitAbi = parseAbi([
  'event Approved(address indexed subject, bool approved)',
  'event Allowed(uint8 kind, address indexed subject, uint256 executableAt)',
  'event Exited(uint8 kind, address indexed subject, uint256 shares, uint256 assets, uint256 penaltyShares, uint256 executableAt, uint256 exitedAt)',
  'event ExitFailed(uint8 kind, address indexed subject, uint256 shares, uint256 executableAt, bytes reason)',
  'function triggers() view returns (uint8)',
  'function maxPenalty() view returns (uint256)',
  'function close()',
]);
const vaultAbi = parseAbi([
  'event Submit(bytes4 indexed selector, bytes data, uint256 executableAt)',
  'function name() view returns (string)',
  'function asset() view returns (address)',
  'function balanceOf(address) view returns (uint256)',
  'function previewRedeem(uint256) view returns (uint256)',
  'function executableAt(bytes) view returns (uint256)',
  'function adaptersLength() view returns (uint256)',
  'function adapters(uint256) view returns (address)',
  'function timelock(bytes4) view returns (uint256)',
  'function approve(address, uint256) returns (bool)',
]);
const adapterAbi = parseAbi([
  'function morpho() view returns (address)',
  'function marketIdsLength() view returns (uint256)',
  'function marketIds(uint256) view returns (bytes32)',
]);
const morphoAbi = parseAbi([
  'function idToMarketParams(bytes32) view returns (address loanToken, address collateralToken, address oracle, address irm, uint256 lltv)',
]);
const erc20Abi = parseAbi(['function symbol() view returns (string)', 'function decimals() view returns (uint8)']);
const watcherAbi = parseAbi([
  'function exits(uint256 chainId, address vault) view returns (address[])',
  'function triggerMask(uint256 chainId, address exit) view returns (uint8)',
]);
const billingAbi = parseAbi([
  'function _SERVICE_PROVIDER() view returns (address)',
  'function debt(address payer) view returns (uint256)',
  'function reserves(address payer) view returns (uint256)',
]);
const OMNI_SYSTEM = '0x8888888888888888888888888888888888888888';

const chainOf = (c) => defineChain({
  id: c.id, name: c.name, nativeCurrency: { name: c.currency ?? 'Ether', symbol: c.currency ?? 'ETH', decimals: 18 },
  rpcUrls: { default: { http: c.rpc } }, blockExplorers: { default: { name: 'Explorer', url: c.explorer } },
  contracts: c.multicall === false ? {} : { multicall3: { address: '0xcA11bde05977b3631167028862bE2a173976CA11' } },
});
// Free RPCs rate-limit bursts: batch JSON-RPC requests, fold contract reads into multicalls, retry on 429.
const transport = (rpcs) => fallback(rpcs.map((r) => http(r, { batch: { batchSize: 20, wait: 30 }, retryCount: 3, retryDelay: 600 })));
const clients = new Map(net.chains.map((c) => [c.id, createPublicClient({ chain: chainOf(c), transport: transport(c.rpc), batch: { multicall: { wait: 30 } } })]));
const lasna = createPublicClient({ chain: chainOf({ ...net.watcher, multicall: false }), transport: transport(net.watcher.rpc) });

const $ = (s, el = document) => el.querySelector(s);
const h = (tag, attrs = {}, ...kids) => {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') el.className = v; else if (k.startsWith('on')) el.addEventListener(k.slice(2), v); else if (v != null) el.setAttribute(k, v);
  }
  for (const k of kids.flat()) if (k != null && k !== false) el.append(k.nodeType ? k : String(k));
  return el;
};
const short = (a) => `${a.slice(0, 6)}…${a.slice(-4)}`;
const link = (chain, kind, value, text) => h('a', { class: 'address', href: `${chain.explorer}/${kind}/${value}`, target: '_blank', rel: 'noopener' }, text ?? short(value));
const when = (t) => new Date(Number(t) * 1000).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
const span = (s) => {
  s = Math.abs(Number(s));
  const d = Math.floor(s / 86400), hr = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60);
  return d ? (hr ? `${d}d ${hr}h` : `${d}d`) : hr ? `${hr}h ${m}m` : `${m}m`;
};
const amount = (v, decimals, symbol) => {
  const n = Number(formatUnits(v, decimals));
  return `${n.toLocaleString(undefined, n > 0 && n < 0.01 ? { maximumSignificantDigits: 2 } : { maximumFractionDigits: 2 })} ${symbol}`;
};

const symbols = new Map();
async function symbolOf(client, token) {
  const key = `${client.chain.id}:${token.toLowerCase()}`;
  if (!symbols.has(key)) symbols.set(key, client.readContract({ address: token, abi: erc20Abi, functionName: 'symbol' }).catch(() => short(token)));
  return symbols.get(key);
}

const times = new Map();
async function timeOf(client, blockNumber) {
  const key = `${client.chain.id}:${blockNumber}`;
  if (!times.has(key)) times.set(key, client.getBlock({ blockNumber }).then((b) => b.timestamp));
  return times.get(key);
}

// Public RPCs cap how many blocks one log query may span (publicnode: 50,000), so ask in chunks below that.
async function logs(client, chain, params) {
  const head = await client.getBlockNumber();
  const chunks = [];
  for (let from = chain.fromBlock; from <= head; from += 49_000n) {
    const to = from + 48_999n > head ? head : from + 48_999n;
    chunks.push(client.getLogs({ ...params, fromBlock: from, toBlock: to }));
  }
  return (await Promise.all(chunks)).flat();
}

/** A queued call as the watcher reads it. Same rules as ProvisoWatcher.decode. */
function readChange(selector, data) {
  const args = `0x${data.slice(10)}`;
  try {
    if (selector === SEL.abs || selector === SEL.rel) {
      const [idData] = decodeAbiParameters([{ type: 'bytes' }, { type: 'uint256' }], args);
      const [id, token] = decodeAbiParameters([{ type: 'string' }, { type: 'address' }], idData);
      if (id === 'collateralToken') return { kind: 1, subject: token };
    } else if (selector === SEL.adapter) {
      return { kind: 2, subject: decodeAbiParameters([{ type: 'address' }], args)[0] };
    } else if (selector === SEL.wait) {
      const [target] = decodeAbiParameters([{ type: 'bytes4' }, { type: 'uint256' }], args);
      if ([SEL.abs, SEL.rel, SEL.adapter].includes(target)) return { kind: 4, subject: null };
    }
  } catch { /* a change this page cannot read is not one Proviso acts on */ }
  return null;
}

const ZERO = '0x0000000000000000000000000000000000000000';

/** A vault's name, asset and the changes it queued that Proviso reads. `submits`: its Submit logs, if already fetched. */
async function vaultInfo(client, chain, vault, submits) {
  const [name, asset] = await Promise.all([
    client.readContract({ address: vault, abi: vaultAbi, functionName: 'name' }).catch(() => ''),
    client.readContract({ address: vault, abi: vaultAbi, functionName: 'asset' }),
  ]);
  const [symbol, decimals] = await Promise.all([
    symbolOf(client, asset), client.readContract({ address: asset, abi: erc20Abi, functionName: 'decimals' }),
  ]);
  submits ??= await logs(client, chain, { address: vault, event: vaultAbi[0] });
  const now = BigInt(Math.floor(Date.now() / 1000));
  const changes = (await Promise.all(submits.map(async (l) => {
    const change = readChange(l.args.selector, l.args.data);
    if (!change) return null;
    const [left, queuedAt, label] = await Promise.all([
      client.readContract({ address: vault, abi: vaultAbi, functionName: 'executableAt', args: [l.args.data] }),
      timeOf(client, l.blockNumber),
      change.subject ? symbolOf(client, change.subject) : '',
    ]);
    return { ...change, executableAt: l.args.executableAt, queuedAt, tx: l.transactionHash, label,
      pending: left !== 0n, ready: left !== 0n && left <= now };
  }))).filter(Boolean);
  return { address: vault, name, asset, symbol, decimals, changes };
}

async function callbackFees(client, payer) {
  const provider = await client.readContract({ address: payer, abi: billingAbi, functionName: '_SERVICE_PROVIDER' }).catch(() => null);
  if (!provider) return { debt: null, reserves: null };
  const [debt, reserves] = await Promise.all(['debt', 'reserves'].map((functionName) =>
    client.readContract({ address: provider, abi: billingAbi, functionName, args: [payer] }).catch(() => null)));
  return { debt, reserves };
}

async function exitInfo(client, r, exitLogs, watched) {
  const mine = exitLogs.filter((l) => l.address.toLowerCase() === r.exit.toLowerCase());
  const [triggers, maxPenalty, balance, fees, mask] = await Promise.all([
    client.readContract({ address: r.exit, abi: exitAbi, functionName: 'triggers' }),
    client.readContract({ address: r.exit, abi: exitAbi, functionName: 'maxPenalty' }),
    client.getBalance({ address: r.exit }),
    callbackFees(client, r.exit),
    net.watcher.policyRouting && !r.earlierFactory ? lasna.readContract({ address: net.watcher.address, abi: watcherAbi,
      functionName: 'triggerMask', args: [BigInt(r.chain.id), r.exit] }).catch(() => null) : null,
  ]);
  const approved = new Map();
  for (const l of mine.filter((l) => l.eventName === 'Approved')) approved.set(l.args.subject.toLowerCase(), l.args.approved ? l.args.subject : null);
  const events = mine.filter((l) => l.eventName !== 'Approved');
  return { ...r, triggers, maxPenalty, balance, ...fees, mask, watched,
    approved: await Promise.all([...approved.values()].filter(Boolean).map((a) => symbolOf(client, a))),
    events: await Promise.all(events.map(async (l) => ({ ...l, at: await timeOf(client, l.blockNumber),
      label: l.args.subject && l.args.subject !== ZERO ? await symbolOf(client, l.args.subject) : '' }))) };
}

/** Everything the ledger shows, in three log queries per chain: registrations, exit events, vault changes. */
async function loadChain(chain) {
  const client = clients.get(chain.id);
  const factoryLogs = await logs(client, chain, { address: chain.factories, events: factoryAbi.slice(0, 2) });
  const closed = new Set(factoryLogs.filter((l) => l.eventName === 'Closed').map((l) => l.args.exit.toLowerCase()));
  const rows = factoryLogs.filter((l) => l.eventName === 'Registered').map((l) => ({ chain, owner: l.args.owner, vault: l.args.vault,
    exit: l.args.exit, closed: closed.has(l.args.exit.toLowerCase()),
    earlierFactory: l.address.toLowerCase() !== chain.factories[0].toLowerCase() }));
  if (!rows.length) return [];
  const vaults = [...new Set(rows.map((r) => r.vault.toLowerCase()))];
  const [exitLogs, submitLogs] = await Promise.all([
    logs(client, chain, { address: rows.map((r) => r.exit), events: exitAbi.slice(0, 4) }),
    logs(client, chain, { address: vaults, event: vaultAbi[0] }),
  ]);
  return Promise.all(vaults.map(async (vault) => {
    const exits = rows.filter((r) => r.vault.toLowerCase() === vault);
    const watching = net.watcher.policyRouting ? null : await lasna.readContract({ address: net.watcher.address,
      abi: watcherAbi, functionName: 'exits', args: [BigInt(chain.id), exits[0].vault] })
      .then((addresses) => addresses.map((a) => a.toLowerCase())).catch(() => null);
    const [info, infos] = await Promise.all([
      vaultInfo(client, chain, exits[0].vault, submitLogs.filter((l) => l.address.toLowerCase() === vault)),
      Promise.all(exits.map((r) => exitInfo(client, r, exitLogs, watching?.includes(r.exit.toLowerCase())))),
    ]);
    return { chain, vault: exits[0].vault, info, exits: infos };
  }));
}

const load = async () => (await Promise.all(net.chains.map(loadChain))).flat();

/* ---------- ledger: three tables, like Proviso's own Queued now and History ---------- */

const RESULT = { Exited: ['Exited', 'r-in'], ExitFailed: ['Exit failed', 'r-out'], Allowed: ['Allowed', 'r-none'] };

const vaultCell = (g) => h('td', {}, vaultName(g), h('span', { class: 'meta' }, `${g.chain.name} · `, link(g.chain, 'address', g.vault)));
const vaultName = (g) => g.info.name || `${g.info.symbol} vault`;
const table = (heads, rows, empty) => rows.length
  ? h('div', { class: 'tbl', role: 'region', tabindex: '0' }, h('table', {},
    h('thead', {}, h('tr', {}, heads.map(([t, cls]) => h('th', { class: cls }, t)))), h('tbody', {}, rows)))
  : h('p', { class: 'empty' }, empty);

function exitsTable(groups) {
  const events = groups.flatMap((g) => g.exits.flatMap((x) => x.events.map((e) => ({ g, x, e })))).sort((a, b) => Number(b.e.at - a.e.at));
  return table([['When'], ['Vault'], ['Change'], ['Result'], ['To the owner', 'num'], ['Penalty', 'num'], ['Ahead of the change']],
    events.map(({ g, e }) => {
      const [word, cls] = RESULT[e.eventName];
      const exited = e.eventName === 'Exited';
      const queued = g.info.changes.find((c) => c.executableAt === e.args.executableAt && c.kind === e.args.kind);
      const early = exited ? e.args.executableAt - e.args.exitedAt : 0n;
      return h('tr', {},
        h('td', {}, h('time', {}, when(e.at)), h('span', { class: 'meta' }, link(g.chain, 'tx', e.transactionHash, 'Transaction'))),
        vaultCell(g),
        h('td', {}, KIND[e.args.kind], e.label ? ` ${e.label}` : ''),
        h('td', {}, h('span', { class: cls }, word),
          e.eventName === 'Allowed' ? h('span', { class: 'meta' }, 'Approved, or not a trigger') : null,
          e.eventName === 'ExitFailed' ? h('span', { class: 'meta' }, 'Over this owner’s highest penalty') : null),
        h('td', { class: 'num mono' }, exited ? amount(e.args.assets, g.info.decimals, g.info.symbol) : ''),
        h('td', { class: 'num mono' }, exited ? (e.args.penaltyShares > 0n ? amount(e.args.penaltyShares, 18, 'shares') : 'none') : ''),
        h('td', { class: 'mono' }, early > 0n ? span(early) : '',
          early > 0n && queued ? h('span', { class: 'meta' }, `of a ${span(e.args.executableAt - queued.queuedAt)} wait`) : null));
    }), 'No exit has been told about a change yet.');
}

function queuedTable(groups) {
  const now = BigInt(Math.floor(Date.now() / 1000));
  const rows = groups.filter((g) => g.exits.some((x) => !x.closed))
    .flatMap((g) => g.info.changes.filter((c) => c.pending).map((c) => ({ g, c }))).sort((a, b) => Number(a.c.executableAt - b.c.executableAt));
  return table([['Can take effect'], ['Vault'], ['Change'], ['Queued']],
    rows.map(({ g, c }) => h('tr', {},
      h('td', {}, h('span', { class: 'mono' }, c.ready ? 'now' : `in ${span(c.executableAt - now)}`), h('span', { class: 'meta' }, when(c.executableAt))),
      vaultCell(g),
      h('td', {}, KIND[c.kind], c.label ? ` ${c.label}` : ''),
      h('td', {}, h('time', {}, when(c.queuedAt)), h('span', { class: 'meta' }, link(g.chain, 'tx', c.tx, 'Transaction'))))),
    'Nothing Proviso reads is queued on a watched vault.');
}

function watchingTable(groups, watcherDebt) {
  const rows = groups.flatMap((g) => g.exits.map((x) => ({ g, x })));
  return table([['Exit'], ['Vault'], ['Leaves on'], ['Approved'], ['Highest penalty', 'num'], ['ETH for callbacks', 'num'], ['Watcher']],
    rows.map(({ g, x }) => {
      const [status, cls] = deliveryStatus(x, watcherDebt, net.watcher.policyRouting);
      return h('tr', {},
        h('td', {}, link(g.chain, 'address', x.exit), h('span', { class: 'meta' }, 'Owner ', link(g.chain, 'address', x.owner))),
        vaultCell(g),
        h('td', { class: 'wrapcell' }, triggerWords(x.triggers)),
        h('td', { class: 'wrapcell' }, x.approved.length ? x.approved.join(', ') : h('span', { class: 'r-none' }, 'nothing')),
        h('td', { class: 'num mono' }, `${Number(formatUnits(x.maxPenalty, 16))}%`),
        h('td', { class: 'num mono' }, amount(x.balance, 18, 'ETH'), h('span', { class: 'meta' },
          x.reserves === null ? 'Fee reserves unknown' : `Fee reserves · ${amount(x.reserves, 18, 'ETH')}`)),
        h('td', {}, h('span', { class: cls }, status),
          x.closed && x.mask > 0 ? h('span', { class: 'meta' }, 'After watcher recovery, call close() again on this exit.') : null,
          !x.closed && (x.debt > 0n || (!x.earlierFactory && watcherDebt > 0n))
          ? h('a', { class: 'meta', href: `https://dev.reactive.network/economy#funding-${x.debt > 0n ? 'callback' : 'reactive'}-contracts`,
              target: '_blank', rel: 'noopener' }, 'How to settle') : null));
    }),
    'No vault is registered yet.');
}

async function renderLedger() {
  const bodies = ['#exits-body', '#queued-body', '#watching-body'].map((s) => $(s));
  $('#read-at').textContent = 'Reading Base Sepolia, Ethereum Sepolia and Reactive Lasna…';
  try {
    const [groups, watcherDebt] = await Promise.all([load(), lasna.readContract({ address: OMNI_SYSTEM, abi: billingAbi,
      functionName: 'debt', args: [net.watcher.address] }).catch(() => null)]);
    bodies[0].replaceChildren(exitsTable(groups));
    bodies[1].replaceChildren(queuedTable(groups));
    bodies[2].replaceChildren(watchingTable(groups, watcherDebt));
    $('#read-at').textContent = `Read ${new Date().toLocaleTimeString(undefined, { timeStyle: 'short' })}`;
  } catch (e) {
    $('#read-at').textContent = '';
    for (const body of bodies) body.replaceChildren();
    bodies[0].replaceChildren(h('p', { class: 'empty' }, h('span', { class: 'r-out' }, `Could not read the chains: ${e.shortMessage ?? e.message}`), ' ',
      h('button', { class: 'btn', onclick: renderLedger }, 'Try again')));
  }
}

/* ---------- setup ---------- */

let wallet, account;
const form = () => $('#setup');

async function connect() {
  if (!window.ethereum) return status('No browser wallet found. Install one, then reload.', 'r-out');
  const chain = net.chains.find((c) => c.id === Number($('#chain').value));
  wallet = createWalletClient({ chain: chainOf(chain), transport: custom(window.ethereum) });
  [account] = await wallet.requestAddresses();
  $('#account').textContent = `Connected ${short(account)}`;
  $('#connect').hidden = true;
  if ($('#vault').value) checkVault();
}

function status(text, cls = '') {
  $('#status').replaceChildren(h('p', { class: cls }, text));
}

async function onChain(chain) {
  wallet = createWalletClient({ account, chain: chainOf(chain), transport: custom(window.ethereum) });
  try {
    await wallet.switchChain({ id: chain.id });
  } catch {
    await wallet.addChain({ chain: chainOf(chain) });
    await wallet.switchChain({ id: chain.id });
  }
}

async function checkVault() {
  const chain = net.chains.find((c) => c.id === Number($('#chain').value));
  const client = clients.get(chain.id);
  const vault = $('#vault').value.trim();
  const out = $('#policy');
  if (!isAddress(vault)) return out.replaceChildren(h('p', { class: 'r-out' }, 'Enter a vault address.'));
  out.replaceChildren(h('p', { class: 'meta' }, 'Reading the vault…'));
  try {
    const info = await vaultInfo(client, chain, getAddress(vault));
    const n = Number(await client.readContract({ address: vault, abi: vaultAbi, functionName: 'adaptersLength' }));
    const adapters = await Promise.all([...Array(n).keys()].map((i) => client.readContract({ address: vault, abi: vaultAbi, functionName: 'adapters', args: [BigInt(i)] })));
    // What the vault lends against now: the collateral of every market its market adapters supply.
    const collateral = new Map();
    for (const a of adapters) {
      try {
        const [morpho, m] = await Promise.all([
          client.readContract({ address: a, abi: adapterAbi, functionName: 'morpho' }),
          client.readContract({ address: a, abi: adapterAbi, functionName: 'marketIdsLength' }),
        ]);
        for (let i = 0n; i < m; i++) {
          const id = await client.readContract({ address: a, abi: adapterAbi, functionName: 'marketIds', args: [i] });
          const p = await client.readContract({ address: morpho, abi: morphoAbi, functionName: 'idToMarketParams', args: [id] });
          if (p[1] !== ZERO) collateral.set(p[1].toLowerCase(), p[1]);
        }
      } catch { /* not a market adapter */ }
    }
    const subjects = [
      ...await Promise.all([...collateral.values()].map(async (t) => ({ address: t, label: await symbolOf(client, t), kind: 'collateral' }))),
      ...adapters.map((a) => ({ address: a, label: short(a), kind: 'adapter' })),
    ];
    const mine = account ? await client.readContract({ address: vault, abi: vaultAbi, functionName: 'balanceOf', args: [account] }) : 0n;
    const value = mine ? await client.readContract({ address: vault, abi: vaultAbi, functionName: 'previewRedeem', args: [mine] }) : 0n;
    const existing = account ? await client.readContract({ address: chain.factories[0], abi: factoryAbi, functionName: 'exitOf', args: [account, vault] }) : null;
    const wait = await client.readContract({ address: vault, abi: vaultAbi, functionName: 'timelock', args: [SEL.abs] });
    const pending = info.changes.filter((c) => c.pending);
    out.replaceChildren(...[
      h('p', {}, h('strong', {}, info.name || `${info.symbol} vault`), ` on ${chain.name}. `,
        account ? `You hold ${amount(value, info.decimals, info.symbol)}. ` : '',
        `New collateral caps wait ${span(wait)} before they can take effect.`),
      wait === 0n ? h('p', { class: 'r-out' }, 'This vault has no wait on new collateral, so an exit can only follow a change, not beat it.') : null,
      pending.length ? h('p', { class: 'r-out' }, `Already queued, so Proviso will not act on these: ${pending.map((c) => KIND[c.kind] + (c.label ? ` ${c.label}` : '')).join('; ')}. Decide on them yourself.`) : null,
      existing && existing !== ZERO
        ? h('p', {}, 'You already registered this vault: exit ', link(chain, 'address', existing), '. ', h('button', { type: 'button', class: 'btn', onclick: () => approve(chain, vault, existing) }, 'Approve shares again'))
        : null,
      h('fieldset', {}, h('legend', {}, 'Approved'),
        subjects.length ? subjects.map((s) => h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'approved', value: s.address, checked: '' }),
          `${s.label} `, h('span', { class: 'meta' }, s.kind === 'adapter' ? 'adapter' : 'collateral it lends against now'))) : h('p', { class: 'meta' }, 'The vault lends against nothing yet.'),
        h('label', {}, 'Also approve', h('input', { id: 'extra', placeholder: 'Token or adapter addresses, comma separated', autocomplete: 'off' }))),
      h('fieldset', {}, h('legend', {}, 'Leave on'),
        Object.entries(KIND).map(([k, v]) => h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'trigger', value: k, checked: '' }), v.toLowerCase(),
          h('span', { class: 'meta' }, k === '4' ? ' on cap increases or new adapters' : ' not on the approved list')))),
      h('div', { class: 'pair' },
        h('label', {}, 'Highest penalty to pay (%)', h('input', { id: 'penalty', type: 'number', min: '0', max: '2', step: '0.001', value: '1' })),
        h('label', {}, 'ETH for callbacks', h('input', { id: 'funding', type: 'number', min: chain.minFunding, step: '0.001', value: '0.003' }))),
      h('button', { type: 'submit', class: 'btn primary', disabled: account ? null : '' }, account ? 'Register this vault' : 'Connect a wallet to register'),
    ].filter(Boolean));
  } catch (e) {
    out.replaceChildren(h('p', { class: 'r-out' }, `Not a Vault V2 this page can read: ${e.shortMessage ?? e.message}`));
  }
}

async function register(ev) {
  ev.preventDefault();
  const chain = net.chains.find((c) => c.id === Number($('#chain').value));
  const client = clients.get(chain.id);
  const vault = getAddress($('#vault').value.trim());
  const extra = $('#extra').value.split(',').map((s) => s.trim()).filter(Boolean);
  if (extra.some((a) => !isAddress(a))) return status('One of the extra addresses is not an address.', 'r-out');
  const approved = [...form().querySelectorAll('input[name=approved]:checked')].map((i) => i.value).concat(extra);
  const triggers = [...form().querySelectorAll('input[name=trigger]:checked')].reduce((t, i) => t | Number(i.value), 0);
  const maxPenalty = BigInt(Math.round(Number($('#penalty').value) * 1e13)) * 1000n;
  try {
    await onChain(chain);
    status('Confirm the registration in your wallet.');
    const hash = await wallet.writeContract({ address: chain.factories[0], abi: factoryAbi, functionName: 'register',
      args: [vault, approved, triggers, maxPenalty], value: parseEther($('#funding').value || '0') });
    status('Registering…');
    await client.waitForTransactionReceipt({ hash });
    const exit = await client.readContract({ address: chain.factories[0], abi: factoryAbi, functionName: 'exitOf', args: [account, vault] });
    await approve(chain, vault, exit);
  } catch (e) {
    status(e.shortMessage ?? e.message, 'r-out');
  }
}

async function approve(chain, vault, exit) {
  const client = clients.get(chain.id);
  try {
    await onChain(chain);
    status('Now approve the exit to spend your vault shares. It can only send them back to you.');
    const hash = await wallet.writeContract({ address: vault, abi: vaultAbi, functionName: 'approve', args: [exit, maxUint256] });
    await client.waitForTransactionReceipt({ hash });
    $('#status').replaceChildren(h('p', { class: 'r-in' }, 'Registered and approved. Check the Watching table for delivery status. ', link(chain, 'address', exit, 'Your exit')));
    renderLedger();
  } catch (e) {
    status(e.shortMessage ?? e.message, 'r-out');
  }
}

$('#chain').replaceChildren(...net.chains.map((c) => h('option', { value: c.id }, c.name)));
$('#chain').addEventListener('change', () => $('#vault').value && checkVault());
$('#vault').addEventListener('change', checkVault);
$('#connect').addEventListener('click', connect);
form().addEventListener('submit', register);
$('#watcher').append(link(net.watcher, 'address', net.watcher.address, `${short(net.watcher.address)} on ${net.watcher.name}`));
renderLedger();
