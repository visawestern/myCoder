/**
 * myCoder — light/dark theme.
 *
 * Default (no saved choice) is always the sci-fi light theme, regardless of
 * the visitor's system color scheme. A saved choice in localStorage wins.
 * The inline boot script in index.html applies the same resolution before
 * first paint (via the `mycoder-theme` key); this module keeps the toggle,
 * persistence, the meta theme-color, and the per-theme backdrop media in
 * sync afterwards.
 */

export const THEME_STORAGE_KEY = 'mycoder-theme';

export const THEME_COLORS = {
  light: '#f5faff',
  dark: '#04060a',
};

/** Pure: a stored value resolves to 'dark' only when it is exactly 'dark'. */
export function resolveTheme(stored) {
  return stored === 'dark' ? 'dark' : 'light';
}

/** Pure: the theme a toggle click switches to. */
export function nextTheme(current) {
  return current === 'dark' ? 'light' : 'dark';
}

/** Pure: meta theme-color for a theme name (garbage resolves to light). */
export function themeColor(theme) {
  return resolveTheme(theme) === 'dark' ? THEME_COLORS.dark : THEME_COLORS.light;
}

function readStoredTheme() {
  try {
    return window.localStorage.getItem(THEME_STORAGE_KEY);
  } catch {
    return null;
  }
}

function storeTheme(theme) {
  try {
    window.localStorage.setItem(THEME_STORAGE_KEY, theme);
  } catch {
    /* Private mode / storage disabled — the toggle still works for the session. */
  }
}

/**
 * Point decorative backdrop media at the active theme's assets.
 * Markup defaults to the light assets; elements carry both variants in
 * `data-light-src` / `data-dark-src`. Only one set of files is ever loaded
 * at a time.
 */
function swapBackdropMedia(theme) {
  const toLight = theme === 'light';

  document.querySelectorAll('img[data-dark-src]').forEach((img) => {
    const target = toLight ? img.dataset.lightSrc : img.dataset.darkSrc;
    if (target && img.getAttribute('src') !== target) {
      img.setAttribute('src', target);
    }
  });

  const video = document.getElementById('heroVideo');
  if (video) {
    const poster = toLight ? video.dataset.lightPoster : video.dataset.darkPoster;
    if (poster && video.getAttribute('poster') !== poster) {
      video.setAttribute('poster', poster);
    }

    let changed = false;
    video.querySelectorAll('source[data-dark-src]').forEach((source) => {
      const target = toLight ? source.dataset.lightSrc : source.dataset.darkSrc;
      if (target && source.getAttribute('src') !== target) {
        source.setAttribute('src', target);
        changed = true;
      }
    });

    if (changed) {
      const wasPlaying = !video.paused;
      video.load();
      if (wasPlaying) {
        const play = video.play();
        if (play && typeof play.catch === 'function') play.catch(() => {});
      }
    }
  }
}

/** Apply a theme to the document and every toggle control. */
export function applyTheme(theme, { persist = false } = {}) {
  const resolved = resolveTheme(theme);
  const doc = document.documentElement;

  /* Animate only the explicit switch, never the initial paint. */
  const root = doc.classList;
  root.add('is-theme-switching');
  doc.dataset.theme = resolved;
  window.setTimeout(() => root.remove('is-theme-switching'), 500);

  const meta = document.querySelector('meta[name="theme-color"]');
  if (meta) meta.setAttribute('content', themeColor(resolved));

  document.querySelectorAll('[data-theme-toggle]').forEach((button) => {
    const toDark = resolved === 'light';
    button.setAttribute('aria-pressed', String(!toDark));
    button.setAttribute(
      'aria-label',
      toDark ? 'Switch to dark theme' : 'Switch to light theme'
    );
    button.title = toDark ? 'Dark theme' : 'Light theme';
  });
  document.querySelectorAll('[data-theme-toggle-label]').forEach((label) => {
    label.textContent = resolved === 'light' ? 'Dark theme' : 'Light theme';
  });

  swapBackdropMedia(resolved);
  if (persist) storeTheme(resolved);
  return resolved;
}

/* ------------------------------------------------------------------ *
 * Toggle wiring (header button + mobile-drawer button stay in sync)
 * ------------------------------------------------------------------ */
export function initTheme() {
  const current = applyTheme(resolveTheme(readStoredTheme()));

  let theme = current;
  document.querySelectorAll('[data-theme-toggle]').forEach((button) => {
    button.addEventListener('click', () => {
      theme = applyTheme(nextTheme(theme), { persist: true });
    });
  });
  return theme;
}
