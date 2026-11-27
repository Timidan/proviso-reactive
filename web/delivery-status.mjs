import { formatUnits } from './viem.js';

export const KIND = { 1: 'New collateral', 2: 'New adapter', 4: 'Shorter wait' };

export function triggerWords(t) {
  return Object.entries(KIND).filter(([k]) => t & Number(k)).map(([, v]) => v.toLowerCase()).join(', ') || 'none';
}

export function deliveryStatus(x, watcherDebt, policyRouting) {
  if (x.closed) {
    if (policyRouting && !x.earlierFactory) {
      if (x.mask === null) return ['Closed · watcher status unknown', 'r-none'];
      if (x.mask > 0) return ['Closed · watcher removal pending', 'r-out'];
    }
    return ['Closed', 'r-none'];
  }
  if (x.debt > 0n) return [`Callbacks blocked · ${formatUnits(x.debt, 18)} ETH owed`, 'r-out'];
  if (policyRouting && x.earlierFactory) return ['Earlier watcher · routing unverified', 'r-none'];
  if (watcherDebt > 0n) return [`Watcher blocked · ${formatUnits(watcherDebt, 18)} lREACT owed`, 'r-out'];
  const triggers = x.triggers & 7;
  if (policyRouting) {
    if (x.mask === null) return ['Watcher policy unknown', 'r-none'];
    if (x.mask !== triggers) return [`Watcher policy differs · ${triggerWords(x.mask)}`, 'r-out'];
  }
  if (triggers === 0) return [policyRouting ? 'Paused' : 'Triggers off', 'r-none'];
  if (!policyRouting && !x.watched) return x.watched === false ? ['Not watching', 'r-out'] : ['Watcher unknown', 'r-none'];
  if (x.debt === null || watcherDebt === null) return ['Debt unknown', 'r-none'];
  return ['Watching', 'r-in'];
}
