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

/**
 * Pure: horizontal offset (px) for a chapter shell as it traverses the
 * viewport. Scrolling down carries the chapter right-to-left for the
 * whole traversal: entering at +amplitude (off to the right), centered
 * halfway through, leaving at -amplitude (off to the left).
 */
export function shellOffsetX(rectTop, rectHeight, viewportHeight, amplitude = 560) {
  const vh = Number(viewportHeight) || 0;
  if (!vh) return 0;
  const h = Number(rectHeight) || 0;
  const p = Math.min(1, Math.max(0, (vh - (Number(rectTop) || 0)) / (vh + h)));
  return Math.round((1 - p * 2) * amplitude);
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
      document
        .querySelectorAll('[data-pages]')
        .forEach((section) =>
          section.classList.toggle(
            'is-page-active',
            hasPage(section.dataset.pages, page)
          )
        );
      document.title = PAGE_TITLES[page] || PAGE_TITLES.home;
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

  /* Scrolling past the end of a page turns to the next tab (from the
     right); scrolling up past the top goes back (from the left). */
  let lastWheelNav = 0;
  window.addEventListener(
    'wheel',
    (event) => {
      if (document.body.classList.contains('nv-menu-open')) return;
      if (event.target.closest?.('input, select, textarea, pre, .nv-pg__stream')) return;

      const now = Date.now();
      if (now - lastWheelNav < 1500) return;

      const page = pageFromHash(window.location.hash) || 'home';
      const doc = document.documentElement;
      const atBottom =
        window.scrollY + window.innerHeight >= doc.scrollHeight - 6;
      const atTop = window.scrollY <= 6;

      if (event.deltaY > 40 && atBottom) {
        const next = adjacentPage(page, 1);
        if (next) {
          lastWheelNav = now;
          window.location.hash = `#/${next}`;
        }
      } else if (event.deltaY < -40 && atTop) {
        const prev = adjacentPage(page, -1);
        if (prev) {
          lastWheelNav = now;
          window.location.hash = `#/${prev}`;
        }
      }
    },
    { passive: true }
  );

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
 * Section shells ride the horizontal conveyor in the same scroll loop:
 * entering from the right, travelling left for the whole traversal.
 * ------------------------------------------------------------------ */
export function initParallax() {
  const backdrops = Array.from(document.querySelectorAll('.nv-backdrop__media'));
  const shells = Array.from(document.querySelectorAll('.nv-section > .nv-shell'));
  if (!backdrops.length && !shells.length) return;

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

    /* Chapter conveyor: each shell travels right-to-left across the
       viewport for its whole traversal — the old chapter exits left,
       the new one enters from the right, horizontally. */
    const amp = Math.min(560, window.innerWidth * 0.42);
    shells.forEach((shell) => {
      const section = shell.closest('[data-pages]');
      if (!section || !section.classList.contains('is-page-active')) return;

      const rect = section.getBoundingClientRect();
      if (rect.bottom < -200 || rect.top > vh + 200) return;

      shell.style.transform = `translate3d(${shellOffsetX(rect.top, rect.height, vh, amp)}px, 0, 0)`;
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
