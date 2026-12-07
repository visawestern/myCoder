/**
 * Unit tests for the pure page-routing logic in navigation.js.
 * Run: node --test src/modules/router.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import { PAGES, pageFromHash, adjacentPage, hasPage, shellOffsetX } from './navigation.js';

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

test('shellOffsetX: chapter travels right-to-left across its whole traversal', () => {
  // rectTop, rectHeight, viewportHeight — section 1000px tall, 1000px viewport
  assert.equal(shellOffsetX(1000, 1000, 1000), 560); // entering: fully right
  assert.equal(shellOffsetX(500, 1000, 1000), 280); // quarter through: still right
  assert.equal(shellOffsetX(0, 1000, 1000), 0); // halfway: centered
  assert.equal(shellOffsetX(-500, 1000, 1000), -280); // three quarters: left
  assert.equal(shellOffsetX(-1000, 1000, 1000), -560); // leaving top: fully left
});

test('shellOffsetX clamps beyond the viewport and honors custom amplitude', () => {
  assert.equal(shellOffsetX(5000, 1000, 1000), 560);
  assert.equal(shellOffsetX(-5000, 1000, 1000), -560);
  assert.equal(shellOffsetX(1000, 1000, 1000, 100), 100);
  assert.equal(shellOffsetX(0, 1000, 0), 0);
});

test('adjacentPage walks the tab order both ways', () => {
  assert.equal(adjacentPage('home', 1), 'models');
  assert.equal(adjacentPage('models', 1), 'gateway');
  assert.equal(adjacentPage('faq', 1), 'access');
  assert.equal(adjacentPage('models', -1), 'home');
  assert.equal(adjacentPage('access', -1), 'faq');
});

test('adjacentPage stops at both ends', () => {
  assert.equal(adjacentPage('home', -1), null);
  assert.equal(adjacentPage('access', 1), null);
  assert.equal(adjacentPage('nope', 1), null);
});

test('hasPage checks multi-page membership (landing + own tab)', () => {
  assert.equal(hasPage('home models', 'models'), true);
  assert.equal(hasPage('home models', 'home'), true);
  assert.equal(hasPage('home models', 'pricing'), false);
  assert.equal(hasPage('home', 'home'), true);
  assert.equal(hasPage('', 'home'), false);
  assert.equal(hasPage(null, 'home'), false);
  assert.equal(hasPage(undefined, 'models'), false);
});


