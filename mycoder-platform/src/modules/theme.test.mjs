/**
 * Unit tests for the pure theme-resolution logic in theme.js.
 * Run: node --test src/modules/theme.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';

import {
  THEME_STORAGE_KEY,
  THEME_COLORS,
  resolveTheme,
  nextTheme,
  themeColor,
} from './theme.js';

test('resolveTheme: saved dark stays dark', () => {
  assert.equal(resolveTheme('dark'), 'dark');
});

test('resolveTheme: saved light stays light', () => {
  assert.equal(resolveTheme('light'), 'light');
});

test('resolveTheme: no saved choice defaults to light (not system)', () => {
  assert.equal(resolveTheme(null), 'light');
  assert.equal(resolveTheme(undefined), 'light');
  assert.equal(resolveTheme(''), 'light');
});

test('resolveTheme: garbage stored value falls back to light', () => {
  assert.equal(resolveTheme('midnight'), 'light');
  assert.equal(resolveTheme('Dark'), 'light');
  assert.equal(resolveTheme(42), 'light');
});

test('nextTheme toggles both ways', () => {
  assert.equal(nextTheme('light'), 'dark');
  assert.equal(nextTheme('dark'), 'light');
  assert.equal(nextTheme('anything'), 'dark');
});

test('themeColor maps each theme to its meta theme-color', () => {
  assert.equal(themeColor('light'), THEME_COLORS.light);
  assert.equal(themeColor('dark'), THEME_COLORS.dark);
  assert.equal(themeColor('garbage'), THEME_COLORS.light);
  assert.match(THEME_COLORS.light, /^#[0-9a-f]{6}$/);
  assert.match(THEME_COLORS.dark, /^#[0-9a-f]{6}$/);
  assert.notEqual(THEME_COLORS.light, THEME_COLORS.dark);
});

test('storage key is stable', () => {
  assert.equal(THEME_STORAGE_KEY, 'mycoder-theme');
});
