/**
 * myCoder — motion.
 *
 * Animations ported from the previous single-page site (navigation.js,
 * content.js, order.js), adapted to this server-rendered multi-page site:
 * scroll reveal, masked heading lines, backdrop parallax, directional page
 * transitions, FAQ height animation, submit spinners. Vanilla JS, no
 * framework. Progressive enhancement: without this file every page renders
 * statically and stays fully usable (CSS gates the hidden initial states
 * behind the `.js` class set by the inline head script).
 */
(() => {
  'use strict';

  const reducedMotion = window.matchMedia(
    '(prefers-reduced-motion: reduce)'
  ).matches;

  /* ------------------------------------------------------------------ *
   * Scroll reveal + masked heading lines
   * ------------------------------------------------------------------ */
  function initReveal() {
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
  function initParallax() {
    const backdrops = Array.from(
      document.querySelectorAll('.nv-backdrop__media')
    );
    if (!backdrops.length || reducedMotion) return;

    let ticking = false;
    const update = () => {
      const vh = window.innerHeight;
      backdrops.forEach((media) => {
        const section = media.closest('section');
        if (!section) return;
        const rect = section.getBoundingClientRect();
        if (rect.bottom < -200 || rect.top > vh + 200) return;
        /* -1 .. 1 across the viewport */
        const progress =
          (rect.top + rect.height / 2 - vh / 2) / (vh / 2 + rect.height / 2);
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

  /* ------------------------------------------------------------------ *
   * Sticky navigation scrolled state
   * ------------------------------------------------------------------ */
  function initNavState() {
    const nav = document.getElementById('nvNav');
    if (!nav) return;
    const update = () =>
      nav.classList.toggle('is-scrolled', window.scrollY > 24);
    update();
    window.addEventListener('scroll', update, { passive: true });
    window.addEventListener('resize', update, { passive: true });
  }

  /* ------------------------------------------------------------------ *
   * Scroll progress — CSS scroll-timeline where supported, JS fallback
   * ------------------------------------------------------------------ */
  function initScrollProgress() {
    if (window.CSS && CSS.supports('animation-timeline: scroll()')) return;
    const bar = document.querySelector('.nv-progress');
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
   * Hero video: play only while visible, poster takes over on failure
   * ------------------------------------------------------------------ */
  function initHeroVideo() {
    const video = document.querySelector('video.nv-backdrop__media');
    if (!video) return;

    const fail = () => {
      video.removeAttribute('autoplay');
      video.pause();
    };
    video.addEventListener('error', fail, true);

    if (!('IntersectionObserver' in window)) return;
    const play = () => {
      const p = video.play();
      if (p && typeof p.catch === 'function') p.catch(() => {});
    };
    const io = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) play();
          else video.pause();
        });
      },
      { threshold: 0.05 }
    );
    io.observe(video);
  }

  /* ------------------------------------------------------------------ *
   * Page transitions — outgoing page slides away (480ms, as before),
   * the incoming one lands from the matching side. Direction follows
   * the header tab order and survives the navigation via sessionStorage.
   * ------------------------------------------------------------------ */
  const ROUTES = ['/', '/models', '/api', '/pricing', '/docs', '/faq', '/buy', '/check'];

  function routeIndex(pathname) {
    const path =
      pathname.length > 1 ? pathname.replace(/\/+$/, '') : pathname;
    const index = ROUTES.indexOf(path);
    return index === -1 ? 0 : index;
  }

  function initPageTransitions() {
    const main = document.querySelector('main');
    if (!main || reducedMotion) return;

    let enteringStarted = false;
    const enter = () => {
      if (enteringStarted) return;
      enteringStarted = true;
      let dir = 'next';
      try {
        const stored = window.sessionStorage.getItem('nv-nav-dir');
        if (stored === 'prev' || stored === 'next') dir = stored;
        window.sessionStorage.removeItem('nv-nav-dir');
      } catch {
        /* Storage unavailable: default direction still animates. */
      }
      document.body.dataset.navDir = dir;
      main.classList.add('is-page-entering');
      main.addEventListener(
        'animationend',
        () => main.classList.remove('is-page-entering'),
        { once: true }
      );
    };

    window.addEventListener('pageshow', () => {
      /* Back/forward cache restores must not stay invisible. */
      main.classList.remove('is-page-leaving');
      enter();
    });

    let leaving = false;
    document.addEventListener('click', (event) => {
      if (leaving) return;
      if (event.button !== 0) return;
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      const link =
        event.target && event.target.closest
          ? event.target.closest('a[href]')
          : null;
      if (!link) return;
      if (link.target && link.target !== '_self') return;
      if (link.hasAttribute('download')) return;
      if (link.classList.contains('nv-theme-toggle')) return;

      const href = link.getAttribute('href');
      if (!href || href.startsWith('#')) return;

      let url;
      try {
        url = new URL(link.href, window.location.href);
      } catch {
        return;
      }
      if (url.origin !== window.location.origin) return;
      if (
        url.pathname === window.location.pathname &&
        url.search === window.location.search
      ) {
        return; /* Same-page anchor or query-free self link: behave natively. */
      }

      const dir =
        routeIndex(url.pathname) >= routeIndex(window.location.pathname)
          ? 'next'
          : 'prev';
      document.body.dataset.navDir = dir;
      try {
        window.sessionStorage.setItem('nv-nav-dir', dir);
      } catch {
        /* Direction falls back to 'next' on the incoming page. */
      }

      const menu = document.getElementById('nvMenu');
      if (menu) menu.checked = false;

      event.preventDefault();
      leaving = true;
      main.classList.add('is-page-leaving');
      window.setTimeout(() => {
        window.location.href = url.href;
      }, 480);
    });
  }

  /* ------------------------------------------------------------------ *
   * FAQ accordion — explicit height animation, as in content.js.
   * The summary/details semantics stay native for keyboard and AT users.
   * ------------------------------------------------------------------ */
  function initFaq() {
    document.querySelectorAll('details.nv-faq__item').forEach((item) => {
      const summary = item.querySelector('summary.nv-faq__q');
      const panel = item.querySelector('.nv-faq__a');
      if (!summary || !panel) return;

      summary.addEventListener('click', (event) => {
        event.preventDefault();
        if (item.dataset.motionBusy) return;
        item.dataset.motionBusy = '1';
        const finish = (fn) =>
          window.setTimeout(() => {
            fn();
            delete item.dataset.motionBusy;
          }, 460);

        if (item.open) {
          panel.style.height = `${panel.scrollHeight}px`;
          void panel.offsetHeight;
          requestAnimationFrame(() => {
            panel.style.height = '0px';
            finish(() => {
              item.open = false;
              panel.style.height = '';
            });
          });
        } else {
          item.open = true;
          panel.style.height = '0px';
          void panel.offsetHeight;
          requestAnimationFrame(() => {
            panel.style.height = `${panel.scrollHeight}px`;
            finish(() => {
              panel.style.height = 'auto';
            });
          });
        }
      });
    });
  }

  /* ------------------------------------------------------------------ *
   * Submit feedback — spinner while the real request is in flight
   * ------------------------------------------------------------------ */
  const PROCESSING = {
    en: 'Processing…',
    ru: 'Обработка…',
    es: 'Procesando…',
    fr: 'Traitement…',
    de: 'Wird verarbeitet…',
    zh: '处理中…',
    ja: '処理中…',
    ko: '처리 중…',
    pt: 'Processando…',
    ar: 'جارٍ المعالجة…',
  };

  function initFormLoading() {
    const langCode = (document.documentElement.lang || 'en').slice(0, 2);
    const label = PROCESSING[langCode] || PROCESSING.en;
    document.querySelectorAll('form.nv-order').forEach((form) => {
      form.addEventListener('submit', () => {
        const btn = form.querySelector('button[type="submit"]');
        if (!btn || btn.classList.contains('is-loading')) return;
        btn.classList.add('is-loading');
        btn.disabled = true;
        btn.innerHTML = `<span class="nv-spinner"></span> ${label}`;
      });
    });
  }

  /* ------------------------------------------------------------------ *
   * Language switcher: submit as soon as a language is picked
   * (the plain GET form still works without JS).
   * ------------------------------------------------------------------ */
  function initLangSelect() {
    document.querySelectorAll('form.nv-lang-form select').forEach((select) => {
      select.addEventListener('change', () => {
        if (select.form) select.form.submit();
      });
    });
  }

  initReveal();
  initParallax();
  initNavState();
  initScrollProgress();
  initHeroVideo();
  initPageTransitions();
  initFaq();
  initFormLoading();
  initLangSelect();
})();
