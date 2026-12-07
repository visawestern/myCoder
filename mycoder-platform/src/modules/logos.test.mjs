/**
 * Every model family in the catalog must render a real brand mark
 * (SVG path from the official logo) — no letter-monogram stand-ins
 * for the major brands.
 * Run: node --test src/modules/logos.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import { MODELS } from '../data.js';
import { FAMILY_LOGO } from './catalog.js';

test('every catalog family has a logo entry', () => {
  const families = [...new Set(MODELS.map((m) => m.family))];
  for (const family of families) {
    assert.ok(FAMILY_LOGO[family], `missing logo for family ${family}`);
  }
});

test('Anthropic family uses the Claude starburst, not the corporate A', () => {
  const logo = FAMILY_LOGO.ANTHROPIC;
  assert.ok(logo.path.startsWith('m4.7144'), 'must be the Claude logo path');
});

test('major brands use real SVG logo paths, not letters', () => {
  for (const family of ['ANTHROPIC', 'OPENAI', 'GOOGLE', 'DEEPSEEK', 'XAI']) {
    if (!MODELS.some((m) => m.family === family)) continue;
    const logo = FAMILY_LOGO[family];
    assert.ok(logo.path && logo.path.length > 60, `${family} logo must be a real path`);
    assert.equal(logo.viewBox, '0 0 24 24');
  }
});
