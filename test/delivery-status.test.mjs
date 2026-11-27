import assert from 'node:assert/strict';
import { deliveryStatus } from '../web/delivery-status.mjs';

const status = (debt, watcherDebt) => deliveryStatus({ debt, triggers: 3, mask: 3 }, watcherDebt, true)[0];
assert.equal(status(0n, 0n), 'Watching');
assert.equal(status(1n, 0n), 'Callbacks blocked · 0.000000000000000001 ETH owed');
assert.equal(status(0n, 1n), 'Watcher blocked · 0.000000000000000001 lREACT owed');
assert.equal(status(null, 0n), 'Debt unknown');
assert.equal(status(0n, null), 'Debt unknown');
assert.equal(deliveryStatus({ closed: true, mask: 2 }, 0n, true)[0], 'Closed · watcher removal pending');
assert.equal(deliveryStatus({ closed: true, mask: 0 }, 0n, true)[0], 'Closed');
