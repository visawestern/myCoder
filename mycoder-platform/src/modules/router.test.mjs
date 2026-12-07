/**
 * Unit tests for the pure page-routing logic in navigation.js.
 * Run: node --test src/modules/router.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import { PAGES, pageFromHash } from './navigation.js';

test('PAGES lists every tab including home', () => {
  assert.deepEqual(PAGES, [
    'home',
    'models',
    'gateway',
    'pricing',
    'playground',
    'documentation',
    'faq',
    'access',
  ]);
});

test('pageFromHash resolves tab hashes', () => {
  assert.equal(pageFromHash('#/models'), 'models');
  assert.equal(pageFromHash('#/documentation'), 'documentation');
  assert.equal(pageFromHash('#/access'), 'access');
  assert.equal(pageFromHash('#/'), 'home');
});

test('pageFromHash resolves empty hashes to home', () => {
  assert.equal(pageFromHash(''), 'home');
  assert.equal(pageFromHash('#'), 'home');
  assert.equal(pageFromHash(null), 'home');
  assert.equal(pageFromHash(undefined), 'home');
});

test('pageFromHash resolves legacy landing anchors to pages', () => {
  assert.equal(pageFromHash('#pricing'), 'pricing');
  assert.equal(pageFromHash('#home'), 'home');
  assert.equal(pageFromHash('#playground'), 'playground');
});

test('pageFromHash ignores in-page anchors (docs subsections)', () => {
  assert.equal(pageFromHash('#docEndpoints'), null);
  assert.equal(pageFromHash('#docRequest'), null);
});

test('pageFromHash falls back to home for unknown tab paths', () => {
  assert.equal(pageFromHash('#/nope'), 'home');
});
