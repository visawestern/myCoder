/**
 * myCoder — use case grid, FAQ accordion, code copy buttons.
 */

const escapeHtml = (value) =>
  String(value).replace(
    /[&<>"']/g,
    (char) =>
      ({
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        '"': '&quot;',
        "'": '&#39;',
      })[char]
  );

/* ------------------------------------------------------------------ *
 * Use case grid
 * ------------------------------------------------------------------ */
export function initUseCases(useCases, icons) {
  const host = document.getElementById('nvUseCases');
  if (!host) return;

  useCases.forEach((use) => {
    const card = document.createElement('article');
    card.className = 'nv-use';

    const path = icons[use.icon] || icons.agent;
    card.innerHTML = `
      <svg class="nv-use__icon" viewBox="0 0 24 24" fill="none" stroke="currentColor"
           stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        ${path}
      </svg>
      <h3>${escapeHtml(use.title)}</h3>
      <p>${escapeHtml(use.body)}</p>
      <span class="nv-use__code">${escapeHtml(use.code)}</span>
    `;

    host.appendChild(card);
  });
}

/* ------------------------------------------------------------------ *
 * FAQ accordion
 * ------------------------------------------------------------------ */
export function initFaq(items) {
  const host = document.getElementById('nvFaq');
  if (!host) return;

  items.forEach((item, index) => {
    const id = `nvFaqPanel${index}`;
    const buttonId = `nvFaqButton${index}`;

    const wrap = document.createElement('div');
    wrap.className = 'nv-faq__item';

    wrap.innerHTML = `
      <h3 style="margin: 0">
        <button class="nv-faq__q" type="button" id="${buttonId}"
                aria-expanded="false" aria-controls="${id}">
          <span>${escapeHtml(item.q)}</span>
          <span class="nv-faq__icon" aria-hidden="true"></span>
        </button>
      </h3>
      <div class="nv-faq__a" id="${id}" role="region" aria-labelledby="${buttonId}">
        <div class="nv-faq__a-inner">${escapeHtml(item.a)}</div>
      </div>
    `;

    const button = wrap.querySelector('.nv-faq__q');
    const panel = wrap.querySelector('.nv-faq__a');

    const toggle = () => {
      const open = wrap.classList.contains('is-open');
      if (open) {
        panel.style.height = `${panel.scrollHeight}px`;
        requestAnimationFrame(() => {
          wrap.classList.remove('is-open');
          button.setAttribute('aria-expanded', 'false');
          panel.style.height = '0px';
        });
      } else {
        wrap.classList.add('is-open');
        button.setAttribute('aria-expanded', 'true');
        panel.style.height = `${panel.scrollHeight}px`;
        /* Collapse after the transition so the height can change on resize. */
        setTimeout(() => {
          if (wrap.classList.contains('is-open')) panel.style.height = 'auto';
        }, 460);
      }
    };

    button.addEventListener('click', toggle);

    /* Keep an open panel correctly sized when the viewport changes. */
    window.addEventListener('resize', () => {
      if (wrap.classList.contains('is-open')) panel.style.height = 'auto';
    });

    host.appendChild(wrap);
  });
}

/* ------------------------------------------------------------------ *
 * Copy-to-clipboard for code samples
 * ------------------------------------------------------------------ */
export function initCopyButtons() {
  document.addEventListener('click', async (event) => {
    const button = event.target.closest('.nv-code__copy');
    if (!button) return;

    const targetId = button.dataset.copyTarget;
    const target = targetId ? document.getElementById(targetId) : null;
    if (!target) return;

    const text = target.innerText;

    try {
      await navigator.clipboard.writeText(text);
    } catch {
      /* Clipboard API may be blocked — fall back to a hidden textarea. */
      const scratch = document.createElement('textarea');
      scratch.value = text;
      scratch.setAttribute('readonly', '');
      scratch.style.position = 'fixed';
      scratch.style.opacity = '0';
      document.body.appendChild(scratch);
      scratch.select();
      try {
        document.execCommand('copy');
      } catch {
        /* Nothing else to try — report failure below. */
      }
      document.body.removeChild(scratch);
    }

    const original = button.textContent;
    button.textContent = 'Copied';
    button.classList.add('is-done');
    setTimeout(() => {
      button.textContent = original;
      button.classList.remove('is-done');
    }, 1800);
  });
}
