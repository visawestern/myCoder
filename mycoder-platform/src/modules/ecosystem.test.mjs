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

test('catalog uses real Zen model ids, not fictional mycoder- ids', () => {
  for (const model of MODELS) {
    assert.ok(!model.id.startsWith('mycoder-'), `${model.id} is still fictional`);
  }
});

test('every use card has a resolvable icon', () => {
  for (const card of USE_CASES) {
    assert.ok(ICONS[card.icon], `${card.title} -> missing icon ${card.icon}`);
  }
});
