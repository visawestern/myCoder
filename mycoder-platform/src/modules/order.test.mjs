/**
 * Unit tests for the pure instant-order logic in order.js.
 * Run: node --test src/modules/order.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import {
  EFFORTS,
  TOKEN_PRESETS,
  TOKENS_MIN,
  TOKENS_MAX,
  getEffort,
  clampTokens,
  blendedRate,
  calculateOrder,
  formatTokens,
  formatMoney,
  generateApiKey,
  generateOrderId,
  maskApiKey,
  buildSnippet,
} from './order.js';

const MODEL = { id: 'mycoder-core-xl', inputRate: 3.0, outputRate: 12.0 };

test('effort tiers are low/medium/high/max with rising multipliers', () => {
  assert.deepEqual(
    EFFORTS.map((e) => e.id),
    ['low', 'medium', 'high', 'max']
  );
  const mults = EFFORTS.map((e) => e.multiplier);
  assert.deepEqual(mults, [1, 1.15, 1.4, 1.8]);
});

test('getEffort falls back to medium for unknown ids', () => {
  assert.equal(getEffort('high').multiplier, 1.4);
  assert.equal(getEffort('nope').id, 'medium');
  assert.equal(getEffort(undefined).id, 'medium');
});

test('token presets are human-scale pack sizes (no four-figure totals)', () => {
  assert.deepEqual(TOKEN_PRESETS, [1_000_000, 2_000_000, 5_000_000, 10_000_000]);
  assert.equal(TOKENS_MAX, 25_000_000);
});

test('clampTokens bounds the slider range and handles garbage', () => {
  assert.equal(clampTokens(5), TOKENS_MIN);
  assert.equal(clampTokens(10 ** 12), TOKENS_MAX);
  assert.equal(clampTokens(10_000_000), 10_000_000);
  assert.equal(clampTokens(NaN), 5_000_000);
  assert.equal(clampTokens('junk'), 5_000_000);
});

test('blendedRate averages input and output rates', () => {
  assert.equal(blendedRate(MODEL), 7.5);
  assert.equal(blendedRate({ inputRate: 0.6, outputRate: 2.4 }), 1.5);
});

test('calculateOrder: tokens x blended rate x effort multiplier', () => {
  const order = calculateOrder({ model: MODEL, effortId: 'high', tokens: 10_000_000 });
  assert.equal(order.tokens, 10_000_000);
  assert.equal(order.rate, 7.5);
  assert.equal(order.multiplier, 1.4);
  assert.equal(order.total, 105);
});

test('calculateOrder clamps tokens and falls back on effort', () => {
  const order = calculateOrder({ model: MODEL, effortId: 'bogus', tokens: 42 });
  assert.equal(order.tokens, TOKENS_MIN);
  assert.equal(order.multiplier, 1.15);
});

test('formatTokens renders compact pack sizes', () => {
  assert.equal(formatTokens(1_000_000), '1M');
  assert.equal(formatTokens(10_000_000), '10M');
  assert.equal(formatTokens(1_500_000), '1.5M');
  assert.equal(formatTokens(500_000), '500K');
  assert.equal(formatTokens(999), '999');
});

test('formatMoney renders two decimals', () => {
  assert.equal(formatMoney(105), '$105.00');
  assert.equal(formatMoney(12.5), '$12.50');
});

test('generateApiKey is mc_demo_ + 48 hex chars from the given bytes', () => {
  const zeros = new Uint8Array(24);
  assert.equal(generateApiKey(zeros), `mc_demo_${'0'.repeat(48)}`);
  assert.match(generateApiKey(new Uint8Array(24).fill(0xab)), /^mc_demo_[0-9a-f]{48}$/);
  assert.equal(generateApiKey().length, 8 + 48);
});

test('generateOrderId is demo_ + 16 hex chars', () => {
  assert.equal(generateOrderId(new Uint8Array(8)), `demo_${'0'.repeat(16)}`);
  assert.match(generateOrderId(), /^demo_[0-9a-f]{16}$/);
});

test('maskApiKey shows prefix and last 4 only', () => {
  const key = `mc_demo_${'a'.repeat(44)}wxyz`;
  const masked = maskApiKey(key);
  assert.ok(masked.startsWith('mc_demo_'));
  assert.ok(masked.endsWith('wxyz'));
  assert.ok(!masked.includes('aaaa'));
});

test('buildSnippet wires baseURL, model, effort and key (OpenAI-compatible)', () => {
  const snippet = buildSnippet({
    apiKey: 'mc_live_testkey',
    modelId: 'mycoder-core',
    effortId: 'high',
  });
  assert.ok(snippet.includes('https://api.mycoder.store/v1'));
  assert.ok(snippet.includes('mycoder-core'));
  assert.ok(snippet.includes('reasoning_effort'));
  assert.ok(snippet.includes('"high"'));
  assert.ok(snippet.includes('mc_live_testkey'));
});
