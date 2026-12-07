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
 * Catalog rendering + filtering
 * ------------------------------------------------------------------ */
export function initCatalog(models) {
  const catalog = document.getElementById('nvCatalog');
  const filters = document.getElementById('nvModelFilters');
  const shownEl = document.getElementById('nvModelShown');
  const totalEl = document.getElementById('nvModelTotal');

  if (!catalog) return;

  const TIER_LABEL = {
    flagship: 'Flagship',
    specialist: 'Specialist',
  };

  const cards = models.map((model, index) => {
    const card = document.createElement('article');
    card.className = 'nv-model';
    card.setAttribute('role', 'listitem');
    card.dataset.caps = model.caps.join(' ');
    card.dataset.index = String(index);
    card.tabIndex = 0;
    card.setAttribute(
      'aria-label',
      `${model.name} — ${model.family}, ${model.context} token context. Press Enter for details.`
    );

    const rate =
      model.outputRate > 0
        ? `$${model.inputRate.toFixed(2)} in / $${model.outputRate.toFixed(2)} out`
        : `$${model.inputRate.toFixed(3)} in`;

    card.innerHTML = `
      <div class="nv-model__head">
        <span class="nv-model__id">
          <i class="nv-model__tier nv-model__tier--${escapeHtml(model.tier)}"></i>
          ${escapeHtml(model.id)}
        </span>
        <span class="nv-model__tier-label" style="font-family: var(--nv-font-mono); font-size: 0.6rem; letter-spacing: 0.18em; text-transform: uppercase; color: var(--nv-text-faint)">
          ${escapeHtml(TIER_LABEL[model.tier] || model.tier)}
        </span>
      </div>
      <h3 class="nv-model__name">${escapeHtml(model.name)}</h3>
      <p class="nv-model__family">${escapeHtml(model.family)}</p>
      <p class="nv-model__desc">${escapeHtml(model.desc)}</p>
      <div class="nv-model__tags">
        ${model.tags.map((tag) => `<span class="nv-tag">${escapeHtml(tag)}</span>`).join('')}
      </div>
      <dl class="nv-model__specs">
        <div class="nv-model__spec">
          <dt>Context</dt><dd>${escapeHtml(model.context)}</dd>
        </div>
        <div class="nv-model__spec">
          <dt>Max output</dt><dd>${escapeHtml(model.output)}</dd>
        </div>
        <div class="nv-model__spec">
          <dt>Input types</dt>
          <dd>${model.modalities.map(escapeHtml).join(' · ')}</dd>
        </div>
        <div class="nv-model__spec">
          <dt>Latency</dt><dd>${escapeHtml(model.latency)}</dd>
        </div>
        <div class="nv-model__spec">
          <dt>Rate / 1M tok</dt><dd><b>${escapeHtml(rate)}</b></dd>
        </div>
      </dl>
    `;

    /* Selecting a card highlights it and syncs the playground. */
    const select = () => {
      cards.forEach((other) => other.classList.remove('is-selected'));
      card.classList.add('is-selected');
      document.dispatchEvent(
        new CustomEvent('mycoder:model-selected', { detail: { id: model.id } })
      );
    };

    card.addEventListener('click', select);
    card.addEventListener('keydown', (event) => {
      if (event.key === 'Enter' || event.key === ' ') {
        event.preventDefault();
        select();
      }
    });

    catalog.appendChild(card);
    return card;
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

  /* ---- filtering ---- */
  const applyFilter = (key) => {
    let visible = 0;

    cards.forEach((card) => {
      const caps = card.dataset.caps.split(' ');
      const match = key === 'all' || caps.includes(key);
      card.hidden = !match;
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
