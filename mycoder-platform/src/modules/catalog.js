/**
 * myCoder — model catalog filtering + cost estimator.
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
 * Catalog: VList with spoilers. Each item shows a prepend tile (model
 * mark), title + subtitle, and the per-1M price in the append slot.
 * Expanding a spoiler reveals the full characteristics; every label
 * carries an info button opening a dropdown explanation card.
 * ------------------------------------------------------------------ */

const INFO = {
  context: {
    title: 'Context window',
    body: 'Total tokens a single request can hold — prompt and response combined. Bigger windows fit whole repositories or long documents in one prompt, but every input token is billed.',
  },
  output: {
    title: 'Max output',
    body: 'The most tokens the model can generate in a single response, regardless of the context window size.',
  },
  inputPrice: {
    title: 'Input price',
    body: 'Billed per 1M input tokens: everything you send — prompts, files, images, and tool results.',
  },
  outputPrice: {
    title: 'Output price',
    body: 'Billed per 1M tokens the model generates. Completion usually costs more per token than input, so long answers dominate the bill.',
  },
  modalities: {
    title: 'Modalities',
    body: 'Input types the model accepts next to the prompt: text, images, video, or audio files.',
  },
  latency: {
    title: 'Latency',
    body: 'Typical time to first token, shown for orientation. Real latency varies with load, prompt size, and reasoning depth.',
  },
  capabilities: {
    title: 'Capabilities',
    body: 'Task tags behind the catalog filters: reasoning depth, coding strength, vision input, raw speed, and long-context endurance.',
  },
  tier: {
    title: 'Tier',
    body: 'Where this model sits in the lineup — from fast economy tiers for bulk work to flagships for the hardest problems.',
  },
};

const TIER_LABEL = {
  flagship: 'Flagship',
  specialist: 'Specialist',
  balanced: 'Balanced',
  fast: 'Fast',
};

const CHEVRON_SVG =
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>';

const INFO_SVG =
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v5"/><path d="M12 8h.01"/></svg>';

function rateText(model) {
  return model.outputRate > 0
    ? `$${model.inputRate.toFixed(2)} in / $${model.outputRate.toFixed(2)} out`
    : `$${model.inputRate.toFixed(2)} in`;
}

function specRows(model) {
  return [
    { key: 'context', label: 'Context window', value: `${model.context} tokens` },
    { key: 'output', label: 'Max output', value: model.output === '—' ? '—' : `${model.output} tokens` },
    { key: 'inputPrice', label: 'Input price', value: `$${model.inputRate.toFixed(2)} / 1M` },
    {
      key: 'outputPrice',
      label: 'Output price',
      value: model.outputRate > 0 ? `$${model.outputRate.toFixed(2)} / 1M` : '—',
    },
    { key: 'modalities', label: 'Modalities', value: model.modalities.join(' · ') },
    { key: 'latency', label: 'Latency', value: model.latency },
    { key: 'tier', label: 'Tier', value: TIER_LABEL[model.tier] || model.tier },
    {
      key: 'capabilities',
      label: 'Capabilities',
      value: model.tags.map((tag) => `<span class="nv-tag">${escapeHtml(tag)}</span>`).join(''),
      html: true,
    },
  ];
}

/* Single shared dropdown card for every info button. */
function createInfoPop(modelsById) {
  const pop = document.createElement('div');
  pop.id = 'nvInfoPop';
  pop.className = 'nv-info-pop';
  pop.setAttribute('role', 'dialog');
  pop.setAttribute('aria-label', 'About this field');
  pop.hidden = true;
  pop.innerHTML = '<strong></strong><p></p>';
  document.body.appendChild(pop);

  const titleEl = pop.querySelector('strong');
  const bodyEl = pop.querySelector('p');
  let openBtn = null;

  const close = () => {
    pop.hidden = true;
    openBtn = null;
  };

  const open = (btn) => {
    let title = 'About';
    let body = '';
    if (btn.dataset.infoModel) {
      const model = modelsById.get(btn.dataset.infoModel);
      if (!model) return;
      title = model.name;
      body = `${model.family} — ${model.desc}`;
    } else {
      const info = INFO[btn.dataset.info];
      if (!info) return;
      title = info.title;
      body = info.body;
    }
    titleEl.textContent = title;
    bodyEl.textContent = body;
    pop.hidden = false;
    openBtn = btn;

    const rect = btn.getBoundingClientRect();
    const popW = 280;
    const left = Math.min(
      Math.max(8, rect.left + rect.width / 2 - popW / 2),
      window.innerWidth - popW - 8
    );
    pop.style.left = `${left}px`;
    const below = rect.bottom + pop.offsetHeight + 18 < window.innerHeight;
    pop.style.top = below ? `${rect.bottom + 10}px` : `${rect.top - pop.offsetHeight - 10}px`;
  };

  document.addEventListener('pointerdown', (event) => {
    if (!openBtn || pop.hidden) return;
    if (!pop.contains(event.target) && !openBtn.contains(event.target)) close();
  });
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') close();
  });
  window.addEventListener('resize', close, { passive: true });
  window.addEventListener('scroll', close, { passive: true, capture: true });

  return { toggle(btn) { openBtn === btn && !pop.hidden ? close() : open(btn); }, close };
}

function renderModelItem(model, modelsById, infoPop) {
  const item = document.createElement('article');
  item.className = 'nv-vitem';
  item.setAttribute('role', 'listitem');
  item.dataset.caps = model.caps.join(' ');
  item.dataset.modelId = model.id;

  const panelId = `nv-vpanel-${model.id.replace(/[^a-z0-9-]/gi, '')}`;
  const tile = model.mark
    ? `<span class="nv-vitem__tile" style="background:${escapeHtml(model.color || '#666')}" aria-hidden="true">${escapeHtml(model.mark)}</span>`
    : '';

  item.innerHTML = `
    <div class="nv-vitem__head" role="button" tabindex="0" aria-expanded="false" aria-controls="${panelId}">
      ${tile}
      <span class="nv-vitem__main">
        <span class="nv-vitem__title">
          ${escapeHtml(model.name)}
          <button type="button" class="nv-info-btn" data-info-model="${escapeHtml(model.id)}" aria-label="About ${escapeHtml(model.name)}">${INFO_SVG}</button>
        </span>
        <span class="nv-vitem__subtitle">${escapeHtml(model.family)} · ${escapeHtml(model.context)} context · ${escapeHtml(model.desc)}</span>
      </span>
      <span class="nv-vitem__append">
        <span class="nv-vitem__price">${escapeHtml(rateText(model))}<small>per 1M</small></span>
        <span class="nv-vitem__chev">${CHEVRON_SVG}</span>
      </span>
    </div>
    <div class="nv-vitem__panel" id="${panelId}" hidden>
      <p class="nv-vitem__desc">${escapeHtml(model.desc)}</p>
      <dl class="nv-vitem__specs">
        ${specRows(model)
          .map(
            (row) => `
          <div class="nv-vitem__spec">
            <dt>
              <span>${escapeHtml(row.label)}</span>
              <button type="button" class="nv-info-btn" data-info="${row.key}" aria-label="About ${escapeHtml(row.label)}">${INFO_SVG}</button>
            </dt>
            <dd>${row.html ? row.value : escapeHtml(row.value)}</dd>
          </div>`
          )
          .join('')}
      </dl>
      <div class="nv-vitem__actions">
        <button type="button" class="nv-btn nv-btn--quiet nv-vitem__action" data-action="playground">Open in Playground</button>
        <button type="button" class="nv-btn nv-btn--primary nv-vitem__action" data-action="order">Buy tokens</button>
      </div>
    </div>
  `;

  const head = item.querySelector('.nv-vitem__head');
  const panel = item.querySelector('.nv-vitem__panel');

  const select = () => {
    document
      .querySelectorAll('.nv-vitem.is-selected')
      .forEach((other) => other.classList.remove('is-selected'));
    item.classList.add('is-selected');
    document.dispatchEvent(
      new CustomEvent('mycoder:model-selected', { detail: { id: model.id } })
    );
  };

  const toggle = () => {
    const open = panel.hidden;
    /* Exclusive spoiler within the same list. */
    item.parentElement
      ?.querySelectorAll('.nv-vitem.is-open')
      .forEach((other) => {
        if (other === item) return;
        other.classList.remove('is-open');
        other.querySelector('.nv-vitem__panel').hidden = true;
        other.querySelector('.nv-vitem__head').setAttribute('aria-expanded', 'false');
      });
    item.classList.toggle('is-open', open);
    panel.hidden = !open;
    head.setAttribute('aria-expanded', String(open));
    if (open) select();
  };

  head.addEventListener('click', (event) => {
    if (event.target.closest('.nv-info-btn')) return;
    toggle();
  });
  head.addEventListener('keydown', (event) => {
    if (event.target.closest('.nv-info-btn')) return;
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      toggle();
    }
  });

  item.querySelectorAll('.nv-info-btn').forEach((btn) =>
    btn.addEventListener('click', (event) => {
      event.stopPropagation();
      infoPop.toggle(btn);
    })
  );

  item.querySelector('[data-action="playground"]')?.addEventListener('click', () => {
    select();
    window.location.hash = '#/playground';
  });
  item.querySelector('[data-action="order"]')?.addEventListener('click', () => {
    const orderSelect = document.getElementById('nvOrderModel');
    if (orderSelect) {
      orderSelect.value = model.id;
      orderSelect.dispatchEvent(new Event('change'));
    }
    window.location.hash = '#/access';
  });

  return item;
}

export function initCatalog(models) {
  const catalog = document.getElementById('nvCatalog');
  const preview = document.getElementById('nvCatalogPreview');
  const filters = document.getElementById('nvModelFilters');
  const shownEl = document.getElementById('nvModelShown');
  const totalEl = document.getElementById('nvModelTotal');
  const previewCount = document.getElementById('nvPreviewCount');

  if (!catalog && !preview) return;

  const modelsById = new Map(models.map((m) => [m.id, m]));
  const infoPop = createInfoPop(modelsById);

  /* Landing preview: first 9 models, same spoiler items. */
  if (preview) {
    models.slice(0, 9).forEach((model) => preview.appendChild(renderModelItem(model, modelsById, infoPop)));
  }
  if (previewCount) previewCount.textContent = String(models.length);

  if (!catalog) return;

  const items = models.map((model) => {
    const item = renderModelItem(model, modelsById, infoPop);
    catalog.appendChild(item);
    return item;
  });

  /* ---- counts ---- */
  const counts = { all: models.length };
  ['reasoning', 'code', 'vision', 'fast', 'longctx'].forEach((cap) => {
    counts[cap] = models.filter((model) => model.caps.includes(cap)).length;
  });

  if (filters) {
    filters.querySelectorAll('.nv-chip').forEach((chip) => {
      const key = chip.dataset.filter;
      const counter = chip.querySelector(`[data-count="${key}"]`);
      if (counter) counter.textContent = String(counts[key] ?? 0);
    });
  }

  if (totalEl) totalEl.textContent = String(models.length);

  /* ---- filtering (full list on the Models page) ---- */
  const applyFilter = (key) => {
    let visible = 0;

    items.forEach((item) => {
      const caps = item.dataset.caps.split(' ').filter(Boolean);
      const match = key === 'all' || caps.includes(key);
      item.hidden = !match;
      if (match) visible += 1;
    });

    if (shownEl) shownEl.textContent = String(visible);

    if (filters) {
      filters.querySelectorAll('.nv-chip').forEach((chip) => {
        const active = chip.dataset.filter === key;
        chip.classList.toggle('is-active', active);
        chip.setAttribute('aria-pressed', String(active));
      });
    }
  };

  if (filters) {
    filters.addEventListener('click', (event) => {
      const chip = event.target.closest('.nv-chip');
      if (!chip) return;
      applyFilter(chip.dataset.filter || 'all');
    });
  }

  applyFilter('all');
}

/* ------------------------------------------------------------------ *
 * Cost estimator
 * ------------------------------------------------------------------ */
export function initEstimator(models) {
  const select = document.getElementById('nvEstModel');
  if (!select) return;

  const tokensInput = document.getElementById('nvEstTokens');
  const tokensVal = document.getElementById('nvEstTokensVal');
  const requestsInput = document.getElementById('nvEstRequests');
  const requestsVal = document.getElementById('nvEstRequestsVal');
  const rateLabel = document.getElementById('nvEstModelRate');
  const costEl = document.getElementById('nvEstCost');
  const metaEl = document.getElementById('nvEstMeta');
  const barEl = document.getElementById('nvEstBar');

  /* Only token-billed models can be estimated. */
  const billable = models.filter((model) => model.inputRate > 0);
  billable.forEach((model) => {
    const option = document.createElement('option');
    option.value = model.id;
    option.textContent = `${model.name} — $${model.inputRate.toFixed(2)} in / $${model.outputRate.toFixed(2)} out per 1M`;
    select.appendChild(option);
  });

  const formatTokens = (n) =>
    n >= 1000000
      ? `${(n / 1000000).toFixed(n % 1000000 === 0 ? 0 : 1)}M`
      : n >= 1000
        ? `${(n / 1000).toFixed(n % 1000 === 0 ? 0 : 1)}K`
        : String(n);

  const formatMoney = (n) =>
    n >= 1000
      ? `$${(n / 1000).toFixed(2)}k`
      : `$${n.toFixed(2)}`;

  const update = () => {
    const model = billable.find((m) => m.id === select.value);
    if (!model) return;

    const tokens = Number(tokensInput?.value || 0);
    const requests = Number(requestsInput?.value || 0);

    /* 70/30 prompt/completion split, matching a typical chat workload. */
    const promptTokens = tokens * 0.7;
    const completionTokens = tokens * 0.3;

    const cost =
      ((promptTokens * model.inputRate + completionTokens * model.outputRate) /
        1000000) *
      requests;

    const totalTokens = tokens * requests;

    if (tokensVal) tokensVal.textContent = formatTokens(tokens);
    if (requestsVal) requestsVal.textContent = formatTokens(requests);
    if (rateLabel) {
      rateLabel.textContent = `$${model.inputRate.toFixed(2)} / $${model.outputRate.toFixed(2)} per 1M`;
    }
    if (costEl) costEl.textContent = formatMoney(cost);
    if (metaEl) {
      metaEl.textContent = `${formatTokens(totalTokens)} tokens/mo · ${formatTokens(
        requests
      )} requests · ${model.name}`;
    }
    if (barEl) {
      /* Scale against a $5k/month reference so the bar stays readable. */
      const pct = Math.min(100, (cost / 5000) * 100);
      barEl.style.width = `${pct}%`;
    }
  };

  select.addEventListener('change', update);
  tokensInput?.addEventListener('input', update);
  requestsInput?.addEventListener('input', update);

  if (billable.length) {
    select.value = billable[0].id;
    update();
  }
}
