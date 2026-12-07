/**
 * Unit tests for model grouping by manufacturer (pure logic in catalog.js).
 * Run: node --test src/modules/catalog.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import { groupModelsByFamily, FAMILY_LABELS } from './catalog.js';

const fake = (id, family) => ({ id, family });

test('groupModelsByFamily groups by family in first-appearance order', () => {
  const groups = groupModelsByFamily([
    fake('a1', 'ANTHROPIC'),
    fake('o1', 'OPENAI'),
    fake('a2', 'ANTHROPIC'),
    fake('d1', 'DEEPSEEK'),
    fake('o2', 'OPENAI'),
  ]);
  assert.deepEqual(
    groups.map((g) => g.family),
    ['ANTHROPIC', 'OPENAI', 'DEEPSEEK']
  );
  assert.deepEqual(
    groups.map((g) => g.items.map((i) => i.id)),
    [['a1', 'a2'], ['o1', 'o2'], ['d1']]
  );
});

test('groupModelsByFamily handles empty and single inputs', () => {
  assert.deepEqual(groupModelsByFamily([]), []);
  const single = groupModelsByFamily([fake('x', 'XAI')]);
  assert.equal(single.length, 1);
  assert.equal(single[0].items.length, 1);
});

test('every major family has a human display label', () => {
  for (const family of ['ANTHROPIC', 'OPENAI', 'GOOGLE', 'DEEPSEEK', 'MOONSHOT']) {
    assert.ok(FAMILY_LABELS[family], `missing label for ${family}`);
    assert.notEqual(FAMILY_LABELS[family], family);
  }
});
