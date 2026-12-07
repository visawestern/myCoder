/**
 * Regression test for the Ecosystem grid: the desktop grid is 4 columns,
 * so the use-case list must fill complete rows (8 cards = 4x2) instead of
 * leaving empty cells. Every card must reference a real catalog model.
 * Run: node --test src/modules/ecosystem.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import { MODELS, USE_CASES, ICONS } from '../data.js';

test('ecosystem grid is complete: 8 use cases fill 4x2', () => {
  assert.equal(USE_CASES.length, 8);
});

test('use-case titles are unique and non-empty', () => {
  const titles = USE_CASES.map((c) => c.title);
  assert.equal(new Set(titles).size, titles.length);
  for (const title of titles) assert.ok(title.trim().length > 0);
});

test('every use card references an existing catalog model', () => {
  const ids = new Set(MODELS.map((m) => m.id));
  for (const card of USE_CASES) {
    assert.ok(ids.has(card.code), `${card.title} -> unknown model ${card.code}`);
  }
});

test('no free models remain in the catalog (id or name)', () => {
  for (const model of MODELS) {
    assert.ok(!/free/i.test(model.id), `${model.id} must be removed`);
    assert.ok(!/free/i.test(model.name), `${model.name} must be removed`);
  }
});

test('no OpenCode Zen branding leaks into catalog/user-facing texts', () => {
  for (const model of MODELS) {
    assert.ok(!/opencode/i.test(model.desc), `${model.id} desc mentions OpenCode`);
    assert.ok(!/opencode/i.test(model.name), `${model.id} name mentions OpenCode`);
  }
});

test('catalog uses real Zen model ids, not fictional mycoder- ids', () => {
  for (const model of MODELS) {
    assert.ok(!model.id.startsWith('mycoder-'), `${model.id} is still fictional`);
  }
});

test('catalog is the full Zen chat list, not a dozen stand-ins', () => {
  assert.ok(MODELS.length >= 40, `expected a full Zen catalog, got ${MODELS.length}`);
});

test('exactly six featured models headline the landing', () => {
  const featured = MODELS.filter((m) => m.featured);
  assert.equal(featured.length, 6);
  const ids = new Set(MODELS.map((m) => m.id));
  for (const id of [
    'claude-opus-4-5',
    'claude-sonnet-4-5',
    'gpt-5.3-codex',
    'gemini-3.5-flash',
    'deepseek-v4-pro',
    'kimi-k2.6',
  ]) {
    assert.ok(ids.has(id), `featured model ${id} missing from catalog`);
    assert.ok(featured.some((m) => m.id === id), `${id} must be featured`);
  }
});

test('every use card has a resolvable icon', () => {
  for (const card of USE_CASES) {
    assert.ok(ICONS[card.icon], `${card.title} -> missing icon ${card.icon}`);
  }
});
