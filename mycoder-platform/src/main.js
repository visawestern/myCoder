/**
 * myCoder — application entry point.
 *
 * Vanilla ES modules. No framework, no runtime dependencies.
 */

import { MODELS, PLANS, USE_CASES, FAQ_ITEMS, ICONS } from './data.js';
import {
  initNav,
  initRouter,
  initCarousel,
  initScrollProgress,
  initReveal,
  initParallax,
} from './modules/navigation.js';
import { initCatalog, initEstimator } from './modules/catalog.js';
import { initPricing } from './modules/pricing.js';
import { initPlayground } from './modules/playground.js';
import { initFaq, initUseCases, initCopyButtons } from './modules/content.js';
import { initOrder } from './modules/order.js';
import { initTheme } from './modules/theme.js';

/* ------------------------------------------------------------------ *
 * Theme (light by default) — before the hero video starts, so the
 * correct loop/poster pair is selected from the first frame.
 * ------------------------------------------------------------------ */
initTheme();
initRouter();
initCarousel();

/* ------------------------------------------------------------------ *
 * Navigation, scroll progress, reveal animations, backdrop parallax
 * ------------------------------------------------------------------ */
initNav();
initScrollProgress();
initReveal();
initParallax();

/* ------------------------------------------------------------------ *
 * Model catalog + cost estimator
 * ------------------------------------------------------------------ */
initCatalog(MODELS);
initEstimator(MODELS);

/* ------------------------------------------------------------------ *
 * Pricing plans
 * ------------------------------------------------------------------ */
initPricing(PLANS);

/* ------------------------------------------------------------------ *
 * Playground
 * ------------------------------------------------------------------ */
initPlayground(MODELS);

/* ------------------------------------------------------------------ *
 * Use cases, FAQ, code copy buttons
 * ------------------------------------------------------------------ */
initUseCases(USE_CASES, ICONS);
initFaq(FAQ_ITEMS);
initCopyButtons();

/* ------------------------------------------------------------------ *
 * Instant token order — checkout issues a key in the browser
 * ------------------------------------------------------------------ */
initOrder(MODELS);

/* ------------------------------------------------------------------ *
 * Hero video: play only when it is actually visible, and degrade
 * gracefully when the asset or codec is unavailable.
 * ------------------------------------------------------------------ */
function initHeroVideo() {
  const video = document.getElementById('heroVideo');
  if (!video) return;

  const fail = () => {
    video.classList.add('is-unavailable');
    video.removeAttribute('autoplay');
  };

  video.addEventListener('error', fail);
  const source = video.querySelector('source');
  if (source) source.addEventListener('error', fail);

  const play = video.play();
  if (play && typeof play.catch === 'function') {
    play.catch(() => {
      /* Autoplay refused — the poster frame remains as the backdrop. */
    });
  }

  if ('IntersectionObserver' in window) {
    const io = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            const p = video.play();
            if (p && typeof p.catch === 'function') p.catch(() => {});
          } else {
            video.pause();
          }
        });
      },
      { threshold: 0.05 }
    );
    io.observe(video);
  }
}

initHeroVideo();
