/**
 * myCoder — navigation, scroll progress, reveal animations, parallax.
 */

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

        links.forEach((link) => link.classList.remove('is-active'));
        if (best && linkFor.has(best)) {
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
 * Backdrop parallax — subtle vertical drift driven by scroll position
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
