/**
 * Unit tests for the pure page-routing logic in navigation.js.
 * Run: node --test src/modules/router.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import {
  PAGES,
  pageFromHash,
  adjacentPage,
  hasPage,
  carouselMaxX,
  clampCarouselX,
  nearestPanelIndex,
  fitScale,
  stepPanelIndex,
} from './navigation.js';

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

test('carouselMaxX is (panels-1) × viewport width', () => {
  assert.equal(carouselMaxX(5, 1000), 4000);
  assert.equal(carouselMaxX(1, 1000), 0);
  assert.equal(carouselMaxX(0, 1000), 0);
});

test('clampCarouselX keeps the track inside its ends', () => {
  assert.equal(clampCarouselX(-50, 4000), 0);
  assert.equal(clampCarouselX(99999, 4000), 4000);
  assert.equal(clampCarouselX(1500, 4000), 1500);
});

test('fitScale shrinks tall panels to exactly one screen high', () => {
  assert.equal(fitScale(1800, 900), 0.5);
  assert.equal(fitScale(800, 900), 1); // already fits: no scaling up
  assert.equal(fitScale(900, 900), 1);
  assert.equal(fitScale(1000, 0), 1); // unknown viewport: leave natural
  assert.equal(fitScale(0, 900), 1);
});

test('stepPanelIndex moves exactly one panel per scroll step', () => {
  assert.equal(stepPanelIndex(0, 120, 9), 1);
  assert.equal(stepPanelIndex(3, 120, 9), 4);
  assert.equal(stepPanelIndex(3, -120, 9), 2);
  assert.equal(stepPanelIndex(0, -120, 9), 0); // clamped at first
  assert.equal(stepPanelIndex(8, 120, 9), 8); // clamped at last
});

test('nearestPanelIndex snaps to the closest panel', () => {
  assert.equal(nearestPanelIndex(0, 1000, 5), 0);
  assert.equal(nearestPanelIndex(1499, 1000, 5), 1);
  assert.equal(nearestPanelIndex(1500, 1000, 5), 2);
  assert.equal(nearestPanelIndex(99999, 1000, 5), 4);
  assert.equal(nearestPanelIndex(100, 0, 5), 0);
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


