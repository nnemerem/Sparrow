import test from 'node:test';
import assert from 'node:assert/strict';
import { ConcurrencyLimiter } from '../src/concurrency.js';

const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

test('limiter never exceeds its permit count, including queued handoff', async () => {
  const limiter = new ConcurrencyLimiter(2);
  let active = 0;
  let maximum = 0;
  let completed = 0;
  await Promise.all(Array.from({ length: 30 }, () => limiter.run(async () => {
    active++;
    maximum = Math.max(maximum, active);
    await delay(Math.floor(Math.random() * 8));
    active--;
    completed++;
  })));
  assert.equal(completed, 30);
  assert.equal(maximum, 2);
  assert.equal(limiter.active, 0);
  assert.equal(limiter.waiting.length, 0);
});

test('limiter releases permits after failures', async () => {
  const limiter = new ConcurrencyLimiter(1);
  await assert.rejects(limiter.run(async () => { throw new Error('expected'); }), /expected/);
  assert.equal(limiter.active, 0);
  assert.equal(await limiter.run(async () => 42), 42);
});
