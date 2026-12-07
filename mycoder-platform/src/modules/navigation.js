/**
 * myCoder — navigation, scroll progress, reveal animations, parallax.
 */

/* ------------------------------------------------------------------ *
 * Tab pages — the header leads to separate pages, not landing anchors.
 * Routes live in the hash: `#/models`, `#/pricing`, … Legacy landing
 * anchors (`#models`) resolve to the same page; in-page anchors on the
 * docs page (`#docEndpoints`) are left alone.
 * ------------------------------------------------------------------ */
export const PAGES = [
  'home',
  'models',
  'gateway',
  'pricing',
  'playground',
  'documentation',
  'faq',
  'access',
];

export const PAGE_TITLES = {
  home: 'myCoder — Unified AI Infrastructure for Production Language Models',
  models: 'Models — myCoder',
  gateway: 'API Access — myCoder',
  pricing: 'Pricing — myCoder',
  playground: 'Playground — myCoder',
  documentation: 'Documentation — myCoder',
  faq: 'FAQ — myCoder',
  access: 'Buy tokens — myCoder',
};

/**
 * Pure: resolve a location hash to a page id.
 * Returns null for in-page anchors that are not pages (e.g. #docEndpoints).
 */
export function pageFromHash(hash) {
  if (!hash || hash === '#' || hash === '#/') return 'home';
  if (hash.startsWith('#/')) {
    const slug = hash.slice(2).split('/')[0];
    return PAGES.includes(slug) ? slug : 'home';
  }
  if (hash.startsWith('#')) {
    const id = hash.slice(1);
    return PAGES.includes(id) ? id : null;
  }
  return 'home';
}

/** Pure: the tab before/after `page`, or null at the ends. */
export function adjacentPage(page, dir) {
  const index = PAGES.indexOf(page);
  if (index === -1) return null;
  return PAGES[index + (dir < 0 ? -1 : 1)] || null;
}

/** Pure: does a section's data-pages list include this page? */
export function hasPage(pagesAttr, page) {
  return String(pagesAttr || '')
    .split(/\s+/)
    .filter(Boolean)
    .includes(page);
}

/** Pure: total horizontal travel of the home carousel track. */
export function carouselMaxX(panelCount, viewportWidth) {
  return Math.max(0, (Math.max(0, Number(panelCount) || 0) - 1) * (Number(viewportWidth) || 0));
}

/** Pure: keep a carousel track position within its ends. */
export function clampCarouselX(x, max) {
  return Math.min(Math.max(0, Number(x) || 0), Math.max(0, Number(max) || 0));
}

/** Pure: index of the panel nearest to a track position. */
export function nearestPanelIndex(x, viewportWidth, panelCount) {
  const vw = Number(viewportWidth) || 0;
  const count = Number(panelCount) || 0;
  if (!vw || count < 1) return 0;
  return Math.min(count - 1, Math.max(0, Math.round((Number(x) || 0) / vw)));
}

/* ------------------------------------------------------------------ *
 * Home carousel — horizontal panels only on the landing. Vertical
 * wheel input drives the track right-to-left proportionally (never
 * rolling back), touch swipes and arrow keys turn panels, and past
 * the halfway point the panel completes to the next slide.
 * Header tab pages are untouched: plain vertical scrolling there.
 * ------------------------------------------------------------------ */
let carouselTargetX = 0;
let carouselCurrentX = 0;

/* Tall home panels are split across neighbouring carousel panels:
   overflowing elements move into the next panel instead of shrinking
   the whole block. Natural sizes stay untouched. */
function panelAvailH(panel) {
  const cs = getComputedStyle(panel);
  return (
    panel.clientHeight -
    (parseFloat(cs.paddingTop) || 0) -
    (parseFloat(cs.paddingBottom) || 0)
  );
}

const MOVABLE_UNIT_TAGS = new Set(['ARTICLE', 'FORM', 'PRE', 'TABLE', 'UL', 'OL', 'DL']);

/* Deepest last movable element inside a shell (never the chapter head).
   Structural units (cards, forms, code blocks, lists) move whole; only
   plain layout wrappers are descended into. */
function findMovable(node, isShell) {
  const kids = Array.from(node.children);
  for (let i = kids.length - 1; i >= 0; i--) {
    const k = kids[i];
    if (k.getClientRects().length === 0) continue;
    if (k.namespaceURI && k.namespaceURI.includes('svg')) continue;
    if (isShell && i === 0 && k.classList.contains('nv-section-head')) continue;
    const className = typeof k.className === 'string' ? k.className : '';
    const classTokens = className.split(/\s+/).filter(Boolean);
    /* Grid items (providers, plans, use-case cards) and code blocks are
       indivisible units — never split their insides across panels. */
    const parentIsGrid =
      node.classList &&
      ['nv-providers', 'nv-plans', 'nv-uses__grid'].some((c) => node.classList.contains(c));
    if (parentIsGrid) return k;
    const isUnit =
      MOVABLE_UNIT_TAGS.has(k.tagName) ||
      className.includes('__item') ||
      classTokens.includes('nv-code') ||
      classTokens.includes('nv-provider');
    if (!isUnit) {
      const deeper = findMovable(k, false);
      if (deeper) return deeper;
    }
    if (isShell && i === 0) continue;
    if (kids.length > 1) return k;
  }
  return null;
}

function splitTallPanels() {
  if (document.body.dataset.route !== 'home') return;
  const panels = Array.from(document.querySelectorAll('[data-pages]')).filter((s) =>
    hasPage(s.dataset.pages, 'home')
  );
  panels.forEach((initialPanel) => {
    /* Walk the chain: fill this panel until it fits, then continue
       splitting the overflow panel the same way, onward. */
    let panel = initialPanel;
    let guard = 0;
    while (panel && guard++ < 60) {
      const shell = panel.querySelector(':scope > .nv-shell');
      if (!shell) return;
      while (shell.scrollHeight > panelAvailH(panel) + 4 && guard++ < 120) {
        const movable = findMovable(shell, true);
        if (!movable) break;
        let next = panel.nextElementSibling;
        if (!next || !next.classList.contains('nv-clone-panel')) {
          next = panel.cloneNode(false);
          next.classList.add('nv-clone-panel');
          next.removeAttribute('id');
          /* Clones are landing-only continuations; tab pages keep the
             original unsplit sections. */
          next.dataset.pages = 'home';
          next.appendChild(shell.cloneNode(false));
          panel.after(next);
        }
        const nextShell = next.querySelector(':scope > .nv-shell');
        if (!nextShell) break;
        nextShell.prepend(movable);
      }
      panel = panel.nextElementSibling?.classList.contains('nv-clone-panel')
        ? panel.nextElementSibling
        : null;
    }
  });
}

function resetCarousel() {
  carouselTargetX = 0;
  carouselCurrentX = 0;
  document.querySelectorAll('main, .nv-carousel__track').forEach((el) => {
    el.style.transform = '';
  });
  const bar = document.getElementById('nvProgress');
  if (bar) bar.style.transform = 'scaleX(0)';
}

export function initCarousel() {
  const main = document.querySelector('main');
  if (!main) return;
  /* The track is translated; main stays the viewport. Transforming main
     itself would clip every panel beyond the first (overflow hidden). */
  if (!main.querySelector('.nv-carousel__track')) {
    const track = document.createElement('div');
    track.className = 'nv-carousel__track';
    Array.from(main.children).forEach((child) => track.appendChild(child));
    main.appendChild(track);
  }
  const trackEl = main.querySelector('.nv-carousel__track');
  main.setAttribute('aria-roledescription', 'carousel');

  const panels = () =>
    Array.from(trackEl.querySelectorAll('[data-pages]')).filter((s) =>
      hasPage(s.dataset.pages, 'home')
    );
  const maxX = () => carouselMaxX(panels().length, window.innerWidth);
  const onHome = () => document.body.dataset.route === 'home';

  let snapTimer = null;
  let wheelOrigin = null;
  const scheduleSnap = (origin) => {
    window.clearTimeout(snapTimer);
    snapTimer = window.setTimeout(() => {
      carouselTargetX = snapForwardOnly(
        carouselTargetX,
        origin,
        window.innerWidth,
        panels().length || 1
      );
      wheelOrigin = null;
    }, 140);
  };

  let lastPanelIndex = -1;

  const loop = () => {
    requestAnimationFrame(loop);
    if (!onHome()) {
      if (trackEl.style.transform) trackEl.style.transform = '';
      return;
    }
    const diff = carouselTargetX - carouselCurrentX;
    carouselCurrentX = Math.abs(diff) < 0.5 ? carouselTargetX : carouselCurrentX + diff * 0.14;
    trackEl.style.transform = `translate3d(${-carouselCurrentX}px, 0, 0)`;
    const bar = document.getElementById('nvProgress');
    const mx = maxX();
    if (bar) bar.style.transform = `scaleX(${mx ? carouselCurrentX / mx : 0})`;
    /* Reveal the arrived panel's content: viewport IO does not reliably
       fire for elements inside the transformed track. */
    const idx = nearestPanelIndex(carouselCurrentX, window.innerWidth, panels().length || 1);
    if (idx !== lastPanelIndex) {
      lastPanelIndex = idx;
      panels()[idx]
        ?.querySelectorAll('.nv-reveal, .nv-mask-line')
        .forEach((el) => el.classList.add('is-in'));
    }
  };
  loop();

  window.addEventListener('resize', () => {
    carouselTargetX = clampCarouselX(carouselTargetX, maxX());
    carouselCurrentX = clampCarouselX(carouselCurrentX, maxX());
    splitTallPanels();
  });
  document.fonts?.ready.then(() => splitTallPanels());
  window.addEventListener('load', () => splitTallPanels());

  /* The wheel drags the track proportionally, line for line. Past the
     halfway point the next panel is pulled in fully; short of it the
     track simply stays where the gesture left it — no rollback. */
  main.addEventListener(
    'wheel',
    (event) => {
      if (!onHome()) return;
      if (event.target.closest?.('input, select, textarea, pre, .nv-pg__stream')) return;
      event.preventDefault();
      const dy = event.deltaMode === 1 ? event.deltaY * 33 : event.deltaY;
      if (wheelOrigin === null) wheelOrigin = carouselTargetX;
      carouselTargetX = clampCarouselX(carouselTargetX + dy, maxX());
      scheduleSnap(wheelOrigin);
    },
    { passive: false }
  );

  window.addEventListener('keydown', (event) => {
    if (!onHome()) return;
    if (event.target.closest?.('input, select, textarea, [contenteditable="true"]')) return;
    const vw = window.innerWidth;
    const count = panels().length || 1;
    const idx = nearestPanelIndex(carouselTargetX, vw, count);
    let next = null;
    if (['ArrowRight', 'ArrowDown', 'PageDown'].includes(event.key)) next = idx + 1;
    else if (['ArrowLeft', 'ArrowUp', 'PageUp'].includes(event.key)) next = idx - 1;
    else if (event.key === 'Home') next = 0;
    else if (event.key === 'End') next = count - 1;
    if (next === null) return;
    event.preventDefault();
    carouselTargetX = Math.min(Math.max(next, 0), count - 1) * vw;
  });

  let touchStart = null;
  main.addEventListener(
    'touchstart',
    (event) => {
      if (!onHome()) return;
      const t = event.touches[0];
      touchStart = { x: t.clientX, y: t.clientY, target: carouselTargetX };
    },
    { passive: true }
  );
  main.addEventListener(
    'touchmove',
    (event) => {
      if (!onHome() || !touchStart) return;
      const t = event.touches[0];
      const dx = touchStart.x - t.clientX;
      const dy = touchStart.y - t.clientY;
      if (Math.abs(dx) > Math.abs(dy) + 6) {
        event.preventDefault();
        carouselTargetX = clampCarouselX(touchStart.target + dx, maxX());
      }
    },
    { passive: false }
  );
  main.addEventListener('touchend', () => {
    if (touchStart) {
      scheduleSnap(touchStart.target);
      touchStart = null;
    }
  });
}

/**
 * Pure: settled track position after a drag that started at `origin`.
 * Past halfway from the origin it completes to the next panel in the
 * drag direction; short of halfway it stays exactly where left
 * (never rolls back).
 */
export function snapForwardOnly(pos, origin, viewportWidth, panelCount) {
  const vw = Number(viewportWidth) || 0;
  if (!vw) return Number(pos) || 0;
  const x = Number(pos) || 0;
  const o = Number(origin) || 0;
  let result = x;
  if (x > o + vw / 2) result = (Math.floor(x / vw) + 1) * vw;
  else if (x < o - vw / 2) result = Math.floor(x / vw) * vw;
  return Math.min(Math.max(result, 0), carouselMaxX(panelCount, vw));
}

export function initRouter() {
  let currentPage = null;
  let leavingTimer = null;
  const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  const applyPage = (page) => {
    const prevIndex = currentPage ? PAGES.indexOf(currentPage) : -1;
    document.body.dataset.navDir =
      PAGES.indexOf(page) >= prevIndex ? 'next' : 'prev';

    const swap = () => {
      document.body.dataset.route = page;
      if (page === 'home') resetCarousel();
      document
        .querySelectorAll('[data-pages]')
        .forEach((section) =>
          section.classList.toggle(
            'is-page-active',
            hasPage(section.dataset.pages, page)
          )
        );
      document.title = PAGE_TITLES[page] || PAGE_TITLES.home;
      /* Tab pages never inherit a drift transform left over from home. */
      document
        .querySelectorAll('.nv-section > .nv-shell')
        .forEach((shell) => {
          shell.style.transform = '';
        });
      document.querySelectorAll('.nv-nav__link').forEach((link) => {
        link.classList.toggle(
          'is-active',
          pageFromHash(link.getAttribute('href')) === page
        );
      });
      window.scrollTo({ top: 0, behavior: 'instant' });
    };

    /* The outgoing page slides away before the incoming one lands, so
       the landing flows into pages (and back) instead of blinking. */
    const outgoing =
      currentPage && currentPage !== page
        ? Array.from(document.querySelectorAll('[data-pages].is-page-active'))
        : [];
    currentPage = page;

    if (!outgoing.length || reducedMotion) {
      swap();
      return;
    }

    outgoing.forEach((section) => section.classList.add('is-page-leaving'));
    window.clearTimeout(leavingTimer);
    leavingTimer = window.setTimeout(() => {
      outgoing.forEach((section) => section.classList.remove('is-page-leaving'));
      swap();
    }, 480);
  };

  const route = () => {
    const page = pageFromHash(window.location.hash);
    if (page) applyPage(page);
  };

  document.addEventListener('click', (event) => {
    const link = event.target.closest?.('a[href^="#/"]');
    if (!link) return;
    const href = link.getAttribute('href');
    if (!pageFromHash(href)) return;
    event.preventDefault();
    if (window.location.hash === href) {
      window.scrollTo({ top: 0, behavior: 'smooth' });
    } else {
      window.location.hash = href;
    }
  });

  window.addEventListener('hashchange', route);

  route();
}

/* ------------------------------------------------------------------ *
 * Sticky navigation, mobile drawer, active-section tracking
 * ------------------------------------------------------------------ */
export function initNav() {
  const nav = document.getElementById('nvNav');
  const burger = document.getElementById('nvBurger');
  const drawer = document.getElementById('nvDrawer');
  const links = Array.from(document.querySelectorAll('.nv-nav__link'));

  /* --- scrolled state --- */
  const onScroll = () => {
    if (!nav) return;
    nav.classList.toggle('is-scrolled', window.scrollY > 24);
  };
  onScroll();
  window.addEventListener('scroll', onScroll, { passive: true });

  /* --- mobile drawer --- */
  const setMenu = (open) => {
    document.body.classList.toggle('nv-menu-open', open);
    if (burger) {
      burger.setAttribute('aria-expanded', String(open));
      burger.setAttribute(
        'aria-label',
        open ? 'Close navigation menu' : 'Open navigation menu'
      );
    }
    if (drawer) drawer.setAttribute('aria-hidden', String(!open));
  };

  if (burger) {
    burger.addEventListener('click', () => {
      setMenu(!document.body.classList.contains('nv-menu-open'));
    });
  }

  drawer?.querySelectorAll('a').forEach((link) => {
    link.addEventListener('click', () => setMenu(false));
  });

  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && document.body.classList.contains('nv-menu-open')) {
      setMenu(false);
      burger?.focus();
    }
  });

  window.addEventListener('resize', () => {
    if (window.innerWidth > 900 && document.body.classList.contains('nv-menu-open')) {
      setMenu(false);
    }
  });

  /* --- active section highlighting --- */
  const sections = Array.from(document.querySelectorAll('[data-nav]'));
  const linkFor = new Map();
  links.forEach((link) => {
    const id = link.getAttribute('href')?.replace('#', '');
    if (id) linkFor.set(id, link);
  });

  if ('IntersectionObserver' in window && sections.length) {
    const visible = new Map();

    const io = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            visible.set(entry.target.dataset.nav, entry.intersectionRatio);
          } else {
            visible.delete(entry.target.dataset.nav);
          }
        });

        let best = null;
        let bestRatio = -1;
        visible.forEach((ratio, id) => {
          if (ratio > bestRatio) {
            bestRatio = ratio;
            best = id;
          }
        });

        /* Sections without a nav link (e.g. ecosystem on home) must not
           clear the router-set active page. */
        if (best && linkFor.has(best)) {
          links.forEach((link) => link.classList.remove('is-active'));
          linkFor.get(best).classList.add('is-active');
        }
      },
      {
        rootMargin: '-45% 0px -45% 0px',
        threshold: [0, 0.15, 0.4, 0.75, 1],
      }
    );

    sections.forEach((section) => io.observe(section));
  }
}

/* ------------------------------------------------------------------ *
 * Scroll progress bar
 * ------------------------------------------------------------------ */
export function initScrollProgress() {
  const bar = document.getElementById('nvProgress');
  if (!bar) return;

  let ticking = false;

  const update = () => {
    /* On home the carousel loop drives the progress bar instead. */
    if (document.body.dataset.route === 'home') {
      ticking = false;
      return;
    }
    const doc = document.documentElement;
    const scrollable = doc.scrollHeight - doc.clientHeight;
    const ratio = scrollable > 0 ? window.scrollY / scrollable : 0;
    bar.style.transform = `scaleX(${Math.min(Math.max(ratio, 0), 1)})`;
    ticking = false;
  };

  update();

  window.addEventListener(
    'scroll',
    () => {
      if (!ticking) {
        ticking = true;
        requestAnimationFrame(update);
      }
    },
    { passive: true }
  );

  window.addEventListener('resize', update, { passive: true });
}

/* ------------------------------------------------------------------ *
 * Scroll reveal + masked heading lines
 * ------------------------------------------------------------------ */
export function initReveal() {
  const revealNodes = Array.from(document.querySelectorAll('.nv-reveal'));
  const maskLines = Array.from(document.querySelectorAll('.nv-mask-line'));

  if (!('IntersectionObserver' in window)) {
    revealNodes.forEach((node) => node.classList.add('is-in'));
    maskLines.forEach((node) => node.classList.add('is-in'));
    return;
  }

  const io = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-in');
          io.unobserve(entry.target);
        }
      });
    },
    { rootMargin: '0px 0px -12% 0px', threshold: 0.08 }
  );

  revealNodes.forEach((node) => io.observe(node));

  /* Masked lines animate once the containing block enters view. */
  const maskIo = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-in');
          maskIo.unobserve(entry.target);
        }
      });
    },
    { rootMargin: '0px 0px -18% 0px', threshold: 0.2 }
  );

  maskLines.forEach((node) => maskIo.observe(node));

}

/* ------------------------------------------------------------------ *
 * Backdrop parallax — subtle vertical drift driven by scroll position.
 * Section shells carry no scroll-linked transform (home horizontal
 * movement is the carousel track in initCarousel).
 * ------------------------------------------------------------------ */
export function initParallax() {
  const backdrops = Array.from(document.querySelectorAll('.nv-backdrop__media'));
  if (!backdrops.length) return;

  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (reduced) return;

  let ticking = false;

  const update = () => {
    const vh = window.innerHeight;

    backdrops.forEach((media) => {
      const section = media.closest('section');
      if (!section) return;

      const rect = section.getBoundingClientRect();
      if (rect.bottom < -200 || rect.top > vh + 200) return;

      /* -1 .. 1 across the viewport */
      const progress = (rect.top + rect.height / 2 - vh / 2) / (vh / 2 + rect.height / 2);
      const offset = progress * -42;

      media.style.transform = `translate3d(0, ${offset.toFixed(2)}px, 0) scale(1.06)`;
    });

    ticking = false;
  };

  update();

  window.addEventListener(
    'scroll',
    () => {
      if (!ticking) {
        ticking = true;
        requestAnimationFrame(update);
      }
    },
    { passive: true }
  );

  window.addEventListener('resize', update, { passive: true });
}
