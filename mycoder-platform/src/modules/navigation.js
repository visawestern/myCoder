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

/* ------------------------------------------------------------------ *
 * Home panel redistribution.
 *
 * Tall landing panels are split WITHOUT touching natural sizes or
 * fonts: whole logical blocks (provider tiles, plan cards, form
 * fields, code blocks, list items) are packed into neighbouring
 * panels. A block that alone exceeds the panel height is expanded
 * into its children, and the wrapper chain (pane, form, column) is
 * cloned around the moved children so styling/identity survive.
 * Nothing is ever split inside a card, code block or table row.
 *
 * The split only exists on the home route: leaving for a tab page
 * restores every moved node to its original parent (see
 * restoreSplits), so tab pages always show the intact sections.
 * ------------------------------------------------------------------ */

/** Pure: greedy whole-block packing for panel splitting. The first
 * chunk may have a smaller budget (the chapter head shares it). */
export function chunkBlockHeights(heights, firstBudget, budget) {
  if (!heights.length) return [];
  const chunks = [[]];
  let used = 0;
  let limit = firstBudget;
  heights.forEach((h, i) => {
    const last = chunks[chunks.length - 1];
    if (used + h > limit && last.length) {
      chunks.push([i]);
      used = h;
      limit = budget;
      return;
    }
    if (!last.length && h > limit && limit < budget) {
      chunks.push([i]);
      used = h;
      limit = budget;
      return;
    }
    last.push(i);
    used += h;
  });
  return chunks;
}

const SPLIT_UNITS = {
  'nv-hero': '.nv-hero__meta, .nv-hero__title, .nv-lead, .nv-hero__actions, .nv-hero__rail',
  'nv-models': '.nv-provider, .nv-models__preview-more',
  'nv-gateway': '.nv-gateway__grid > div',
  'nv-pricing': '.nv-plan, .nv-estimator, .nv-demo-note',
  'nv-playground-section': '.nv-pg__pane',
  'nv-uses': '.nv-use',
  'nv-docs': '.nv-docs__grid > div',
  'nv-faq-section': '.nv-faq__item',
  'nv-access': '.nv-access__grid > div',
};

/* Blocks that must never be opened up, even when taller than a panel:
   they move whole (or stay clipped) instead of fragmenting. */
const NEVER_EXPAND =
  '.nv-code, .nv-plan, .nv-provider, .nv-use, .nv-faq__item, .nv-order__summary, .nv-endpoints__row, pre, table';

let splitActive = false;
const splitRecords = [];

/* Natural content height: flex-column items can be stretched taller
   than their content by the layout, which would over-read here. */
function splitNaturalH(el) {
  if (!el || el.matches(NEVER_EXPAND)) return el ? el.offsetHeight : 0;
  const cs = getComputedStyle(el);
  const kids = Array.from(el.children).filter(splitVisible);
  if (cs.display !== 'flex' || !cs.flexDirection.startsWith('column') || !kids.length) {
    return el.offsetHeight;
  }
  const gap = parseFloat(cs.rowGap) || 0;
  const pad = (parseFloat(cs.paddingTop) || 0) + (parseFloat(cs.paddingBottom) || 0);
  return (
    pad +
    kids.reduce((a, k) => a + splitNaturalH(k), 0) +
    gap * Math.max(0, kids.length - 1)
  );
}

function splitVisible(el) {
  return el.getClientRects().length > 0 && el.offsetHeight > 0;
}

/* Ancestor chain from the element's parent up to the shell's child. */
function wrapperChain(el, shell) {
  const chain = [];
  let node = el.parentElement;
  while (node && node !== shell) {
    chain.push(node);
    node = node.parentElement;
  }
  return chain;
}

/* Expand oversized blocks into their children (recursively, bounded),
   recording the wrapper chain each surviving block needs. */
function collectSplitItems(shell, selector, avail) {
  const units = Array.from(shell.querySelectorAll(selector)).filter(splitVisible);
  return expandSplitItems(
    units.map((el) => ({ el, wrappers: wrapperChain(el, shell) })),
    avail
  );
}

function collectUnitItems(unit, shell, avail) {
  return expandSplitItems([{ el: unit, wrappers: wrapperChain(unit, shell) }], avail);
}

function expandSplitItems(items, avail) {
  for (let depth = 0; depth < 6; depth++) {
    let expanded = false;
    const next = [];
    items.forEach((item) => {
      const el = item.el;
      if (
        splitNaturalH(el) > avail &&
        el.children.length > 0 &&
        !el.matches(NEVER_EXPAND)
      ) {
        const kids = Array.from(el.children).filter(splitVisible);
        if (kids.length) {
          expanded = true;
          kids.forEach((kid) =>
            next.push({ el: kid, wrappers: [el, ...item.wrappers] })
          );
          return;
        }
      }
      next.push(item);
    });
    items = next;
    if (!expanded) break;
  }
  return items;
}

/* Group items that share a grid row (same wrapper, same top edge):
   row-mates share one row height instead of stacking vertically. */
function groupSplitRows(items) {
  const rows = [];
  items.forEach((item) => {
    const parent = item.wrappers[0] || null;
    const top = Math.round(item.el.getBoundingClientRect().top);
    const last = rows[rows.length - 1];
    if (last && last.parent === parent && Math.abs(last.top - top) <= 2) {
      last.items.push(item);
      last.height = Math.max(last.height, splitNaturalH(item.el));
      return;
    }
    rows.push({ parent, top, items: [item], height: splitNaturalH(item.el) });
  });
  /* A row's effective height is its pitch to the next row in the same
     wrapper (row height + gap), so packed rows sum to the grid height. */
  rows.forEach((row, i) => {
    const next = rows[i + 1];
    if (next && next.parent === row.parent) {
      row.height = Math.max(row.height, next.top - row.top);
    }
  });
  return rows;
}

function makeClonePanel(panel, shell) {
  const clone = panel.cloneNode(false);
  clone.classList.add('nv-clone-panel');
  clone.removeAttribute('id');
  clone.dataset.pages = 'home';
  const backdrop = panel.querySelector(':scope > .nv-backdrop');
  if (backdrop) clone.appendChild(backdrop.cloneNode(true));
  const cloneShell = shell.cloneNode(false);
  clone.appendChild(cloneShell);
  return { panel: clone, shell: cloneShell, items: [], wrapperMap: new Map() };
}

/* Place an item into a panel record, cloning its wrapper chain there
   when needed. Items already in the original panel stay untouched. */
function placeSplitItem(rec, item, recordMove, prepend = false) {
  rec.items.push(item);
  if (rec.wrapperMap === null) return; // original panel, chunk 0
  let parent = rec.shell;
  const chain = [...item.wrappers].reverse();
  chain.forEach((wrap) => {
    if (!rec.wrapperMap.has(wrap)) {
      const wrapClone = wrap.cloneNode(false);
      wrapClone.removeAttribute('id');
      rec.wrapperMap.set(wrap, wrapClone);
      parent.appendChild(wrapClone);
    }
    parent = rec.wrapperMap.get(wrap);
  });
  if (recordMove) {
    splitRecords.push({
      el: item.el,
      parent: item.el.parentElement,
      next: item.el.nextElementSibling,
    });
  }
  if (prepend) parent.prepend(item.el);
  else parent.appendChild(item.el);
}

/* Sections whose top-level units are side-by-side columns: each
   column becomes its own sequence of panels instead of interleaving
   blocks from both columns into one shared vertical flow. */
const COLUMN_SECTIONS = new Set(['nv-gateway', 'nv-playground-section', 'nv-docs', 'nv-access']);

function splitSection(panel) {
  const shell = panel.querySelector(':scope > .nv-shell');
  if (!shell) return;
  const key = Object.keys(SPLIT_UNITS).find((c) => panel.classList.contains(c));
  const selector = key && SPLIT_UNITS[key];
  if (!selector) return;

  const avail = panelAvailH(panel);
  if (avail <= 0 || shell.scrollHeight <= avail + 4) return;

  const topUnits = Array.from(shell.querySelectorAll(selector)).filter(splitVisible);
  if (!topUnits.length) return;

  /* Build the ordered list of chunks (each chunk = rows of items). */
  const chunkList = [];
  if (COLUMN_SECTIONS.has(key)) {
    const headEl = shell.querySelector(':scope > .nv-section-head');
    let headH = 0;
    if (headEl) {
      const cs = getComputedStyle(headEl);
      headH = headEl.offsetHeight + (parseFloat(cs.marginBottom) || 0);
    }
    let first = true;
    topUnits.forEach((unit) => {
      const items = collectUnitItems(unit, shell, avail);
      const rows = groupSplitRows(items);
      const firstBudget = first ? Math.max(0, avail - headH) : avail;
      chunkBlockHeights(
        rows.map((r) => r.height),
        firstBudget,
        avail
      ).forEach((chunk, ci) =>
        chunkList.push({ rows: chunk.map((i) => rows[i]), first: first && ci === 0 })
      );
      first = false;
    });
  } else {
    const items = collectSplitItems(shell, selector, avail);
    if (items.length < 2) return;
    const rows = groupSplitRows(items);
    const totalEff = rows.reduce((a, r) => a + r.height, 0);
    const nonUnitH = Math.max(0, shell.scrollHeight - totalEff);
    chunkBlockHeights(
      rows.map((r) => r.height),
      Math.max(0, avail - nonUnitH),
      avail
    ).forEach((chunk, ci) =>
      chunkList.push({ rows: chunk.map((i) => rows[i]), first: ci === 0 })
    );
  }
  if (chunkList.length < 2) return;

  panel.dataset.splitDone = '1';

  const records = [{ panel, shell, items: [], wrapperMap: null }];
  let anchor = panel;
  chunkList.forEach(({ rows, first }) => {
    if (!first) {
      const rec = makeClonePanel(panel, shell);
      anchor.after(rec.panel);
      anchor = rec.panel;
      records.push(rec);
    }
    const rec = records[records.length - 1];
    rows.forEach((row) =>
      row.items.forEach((item) => placeSplitItem(rec, item, !first))
    );
  });

  /* Self-correct with real layout: a panel that still overflows hands
     its last whole block to the front of the neighbouring panel. */
  for (let r = 0; r < records.length; r++) {
    const rec = records[r];
    let guard = 0;
    while (rec.shell.scrollHeight > panelAvailH(rec.panel) + 4 && rec.items.length > 1 && guard++ < 40) {
      const item = rec.items.pop();
      let nextRec = records[r + 1];
      if (!nextRec) {
        nextRec = makeClonePanel(panel, shell);
        rec.panel.after(nextRec.panel);
        records.splice(r + 1, 0, nextRec);
      }
      placeSplitItem(nextRec, item, true, true);
    }
  }

  /* Drop clone panels that ended up empty, and hide wrappers that
     lost every child to a neighbouring panel (originals only). */
  records.forEach((rec) => {
    if (rec.panel !== panel && rec.shell.children.length === 0) rec.panel.remove();
  });
  const seenWrappers = new Set();
  chunkList.forEach(({ rows }) =>
    rows.forEach((row) =>
      row.items.forEach((item) =>
        item.wrappers.forEach((wrap) => {
          if (!seenWrappers.has(wrap)) {
            seenWrappers.add(wrap);
            if (
              !Array.from(wrap.children).some((c) => c.getBoundingClientRect().height > 0)
            ) {
              wrap.classList.add('nv-split-emptied');
            }
          }
        })
      )
    )
  );
}

function splitTallPanels() {
  if (document.body.dataset.route !== 'home' || splitActive) return;
  splitActive = true;
  Array.from(document.querySelectorAll('[data-pages]'))
    .filter((s) => hasPage(s.dataset.pages, 'home') && !s.classList.contains('nv-clone-panel'))
    .forEach(splitSection);
}

/* Undo the home split: every moved block returns to its original
   parent and position, clone panels disappear. */
function restoreSplits() {
  if (!splitActive) return;
  splitActive = false;
  for (let i = splitRecords.length - 1; i >= 0; i--) {
    const rec = splitRecords[i];
    if (!rec.parent || rec.el.parentElement === rec.parent) continue;
    if (rec.next && rec.next.parentElement === rec.parent) {
      rec.parent.insertBefore(rec.el, rec.next);
    } else {
      rec.parent.appendChild(rec.el);
    }
  }
  splitRecords.length = 0;
  document.querySelectorAll('.nv-clone-panel').forEach((clone) => clone.remove());
  document
    .querySelectorAll('.nv-split-emptied')
    .forEach((el) => el.classList.remove('nv-split-emptied'));
  document
    .querySelectorAll('[data-split-done]')
    .forEach((el) => el.removeAttribute('data-split-done'));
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
  });
  const fontsReady = document.fonts?.ready || Promise.resolve();
  const pageLoaded =
    document.readyState === 'complete'
      ? Promise.resolve()
      : new Promise((resolve) => window.addEventListener('load', resolve, { once: true }));
  Promise.all([fontsReady, pageLoaded]).then(() => splitTallPanels());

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
      if (page === 'home') {
        resetCarousel();
        requestAnimationFrame(() => splitTallPanels());
      } else {
        restoreSplits();
      }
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
