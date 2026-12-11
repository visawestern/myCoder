/**
 * myCoder — instant token order.
 *
 * Pick a model, an effort tier, and a token pack; the price updates live
 * and the button shows a DEMO preview of the order. Nothing is paid and
 * the sample key (mc_demo_…) is not valid: it must never look like a real
 * live key or a completed payment (audit 2026-12-11, D2). Real keys and
 * top-ups go through the store's /v1/keys and /v1/checkout.
 */

/* ------------------------------------------------------------------ *
 * Pure logic (unit-tested in order.test.mjs)
 * ------------------------------------------------------------------ */

export const EFFORTS = [
  { id: 'low', label: 'Low', multiplier: 1 },
  { id: 'medium', label: 'Medium', multiplier: 1.15 },
  { id: 'high', label: 'High', multiplier: 1.4 },
  { id: 'max', label: 'Max', multiplier: 1.8 },
];

export const TOKEN_PRESETS = [1_000_000, 2_000_000, 5_000_000, 10_000_000];
export const TOKENS_MIN = 100_000;
export const TOKENS_MAX = 25_000_000;
const TOKENS_DEFAULT = 5_000_000;

export function getEffort(effortId) {
  return EFFORTS.find((e) => e.id === effortId) || EFFORTS[1];
}

export function clampTokens(value) {
  const n = Number(value);
  if (!Number.isFinite(n) || n <= 0) return TOKENS_DEFAULT;
  return Math.min(TOKENS_MAX, Math.max(TOKENS_MIN, Math.round(n)));
}

/** Blended per-1M rate: mean of input and output rates. */
export function blendedRate(model) {
  return (Number(model?.inputRate || 0) + Number(model?.outputRate || 0)) / 2;
}

export function calculateOrder({ model, effortId, tokens }) {
  const clamped = clampTokens(tokens);
  const effort = getEffort(effortId);
  const rate = blendedRate(model);
  return {
    tokens: clamped,
    effort,
    multiplier: effort.multiplier,
    rate,
    total: (clamped / 1_000_000) * rate * effort.multiplier,
  };
}

export function formatTokens(value) {
  const n = Number(value) || 0;
  if (n >= 1_000_000) {
    const m = n / 1_000_000;
    return `${Number.isInteger(m) ? m : m.toFixed(1)}M`;
  }
  if (n >= 1_000) return `${Math.round(n / 1_000)}K`;
  return `${n}`;
}

export function formatMoney(value) {
  return `$${Number(value || 0).toFixed(2)}`;
}

function bytesToHex(bytes, length) {
  const out = new Uint8Array(length);
  if (bytes && bytes.length) out.set(bytes.subarray(0, length));
  else if (globalThis.crypto?.getRandomValues) globalThis.crypto.getRandomValues(out);
  return Array.from(out, (b) => b.toString(16).padStart(2, '0')).join('');
}

export function generateApiKey(bytes) {
  return `mc_demo_${bytesToHex(bytes, 24)}`;
}

export function generateOrderId(bytes) {
  return `demo_${bytesToHex(bytes, 8)}`;
}

export function maskApiKey(key) {
  const k = String(key || '');
  return `${k.slice(0, 8)}${'•'.repeat(24)}${k.slice(-4)}`;
}

export function buildSnippet({ apiKey, modelId, effortId }) {
  const effort = getEffort(effortId);
  return `import OpenAI from "openai";

const client = new OpenAI({
  apiKey: "${apiKey}",
  baseURL: "https://api.mycoder.store/v1",
});

const response = await client.chat.completions.create({
  model: "${modelId}",
  reasoning_effort: "${effort.id}",
  messages: [{ role: "user", content: "Hello, myCoder." }],
});

console.log(response.choices[0].message.content);`;
}

/* ------------------------------------------------------------------ *
 * DOM wiring
 * ------------------------------------------------------------------ */

async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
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
      /* Clipboard unavailable — nothing else to try. */
    }
    document.body.removeChild(scratch);
  }
}

export function initOrder(models) {
  const select = document.getElementById('nvOrderModel');
  const body = document.getElementById('nvOrderBody');
  const result = document.getElementById('nvOrderResult');
  const buyBtn = document.getElementById('nvOrderBuy');
  if (!select || !body || !result || !buyBtn || !Array.isArray(models) || !models.length) {
    return;
  }

  const rateLabel = document.getElementById('nvOrderModelRate');
  const tokensInput = document.getElementById('nvOrderTokens');
  const tokensVal = document.getElementById('nvOrderTokensVal');
  const sumRate = document.getElementById('nvOrderRate');
  const sumEffort = document.getElementById('nvOrderEffortVal');
  const sumTokens = document.getElementById('nvOrderTokensSum');
  const sumTotal = document.getElementById('nvOrderTotal');
  const effortBtns = Array.from(document.querySelectorAll('#nvOrderEfforts [data-effort]'));
  const presetBtns = Array.from(document.querySelectorAll('#nvOrderPresets [data-tokens]'));

  /* Model options mirror the estimator/playground selects. */
  select.innerHTML = models
    .map(
      (m) =>
        `<option value="${m.id}">${m.name} — $${m.inputRate.toFixed(2)} in / $${m.outputRate.toFixed(2)} out per 1M</option>`
    )
    .join('');

  let effortId = 'medium';
  let tokens = TOKENS_DEFAULT;
  const buyLabel = buyBtn.innerHTML;

  const currentModel = () => models.find((m) => m.id === select.value) || models[0];

  const render = () => {
    const model = currentModel();
    const order = calculateOrder({ model, effortId, tokens });

    if (rateLabel) {
      rateLabel.textContent = `$${model.inputRate.toFixed(2)} in / $${model.outputRate.toFixed(2)} out`;
    }
    if (tokensInput && Number(tokensInput.value) !== tokens) tokensInput.value = String(tokens);
    if (tokensVal) tokensVal.textContent = formatTokens(tokens);
    if (sumRate) sumRate.textContent = `${formatMoney(order.rate)} / 1M blended`;
    if (sumEffort) sumEffort.textContent = `${order.effort.label} ×${order.multiplier}`;
    if (sumTokens) sumTokens.textContent = tokens.toLocaleString('en-US');
    if (sumTotal) sumTotal.textContent = formatMoney(order.total);

    effortBtns.forEach((btn) => {
      const active = btn.dataset.effort === effortId;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', String(active));
    });
    presetBtns.forEach((btn) => {
      const active = Number(btn.dataset.tokens) === tokens;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', String(active));
    });
    return order;
  };

  select.addEventListener('change', render);
  tokensInput?.addEventListener('input', () => {
    tokens = clampTokens(tokensInput.value);
    render();
  });
  effortBtns.forEach((btn) =>
    btn.addEventListener('click', () => {
      effortId = btn.dataset.effort;
      render();
    })
  );
  presetBtns.forEach((btn) =>
    btn.addEventListener('click', () => {
      tokens = clampTokens(Number(btn.dataset.tokens));
      render();
    })
  );

  /* --- demo preview: nothing is paid, the sample key is not valid --- */
  const keyCode = document.getElementById('nvOrderKey');
  const keyToggle = document.getElementById('nvOrderKeyToggle');
  const keyCopy = document.getElementById('nvOrderKeyCopy');
  let issuedKey = '';
  let keyShown = false;

  buyBtn.addEventListener('click', () => {
    if (buyBtn.classList.contains('is-loading')) return;
    const model = currentModel();
    const order = calculateOrder({ model, effortId, tokens });

    buyBtn.classList.add('is-loading');
    buyBtn.disabled = true;
    buyBtn.innerHTML = '<span class="nv-spinner"></span> Preparing preview…';

    window.setTimeout(() => {
      issuedKey = generateApiKey();
      keyShown = false;

      const setText = (id, text) => {
        const el = document.getElementById(id);
        if (el) el.textContent = text;
      };
      setText('nvOrderId', generateOrderId());
      setText('nvOrderCredited', `${formatTokens(order.tokens)} tokens`);
      setText('nvOrderChoice', `${model.name} · ${order.effort.label} effort`);
      setText('nvOrderPaid', formatMoney(order.total));
      if (keyCode) {
        keyCode.textContent = maskApiKey(issuedKey);
        keyCode.dataset.key = issuedKey;
      }
      if (keyToggle) {
        keyToggle.textContent = 'Show';
        keyToggle.setAttribute('aria-pressed', 'false');
      }
      setText('nvOrderSnippet', buildSnippet({
        apiKey: issuedKey,
        modelId: model.id,
        effortId: order.effort.id,
      }));

      body.hidden = true;
      result.hidden = false;
      buyBtn.classList.remove('is-loading');
      buyBtn.disabled = false;
      buyBtn.innerHTML = buyLabel;
      result.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    }, 900);
  });

  keyToggle?.addEventListener('click', () => {
    if (!issuedKey) return;
    keyShown = !keyShown;
    if (keyCode) keyCode.textContent = keyShown ? issuedKey : maskApiKey(issuedKey);
    keyToggle.textContent = keyShown ? 'Hide' : 'Show';
    keyToggle.setAttribute('aria-pressed', String(keyShown));
  });

  keyCopy?.addEventListener('click', async () => {
    if (!issuedKey) return;
    await copyText(issuedKey);
    const original = keyCopy.textContent;
    keyCopy.textContent = 'Copied';
    keyCopy.classList.add('is-done');
    window.setTimeout(() => {
      keyCopy.textContent = original;
      keyCopy.classList.remove('is-done');
    }, 1800);
  });

  document.getElementById('nvOrderAgain')?.addEventListener('click', () => {
    result.hidden = true;
    body.hidden = false;
    render();
  });

  render();
}
