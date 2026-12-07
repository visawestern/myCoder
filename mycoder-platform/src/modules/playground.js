/**
 * myCoder — playground.
 *
 * The completion is a LOCAL, canned simulation. Nothing is sent to a model
 * provider, and the UI states this explicitly.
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

/**
 * Canned response bodies. Each is a plausible completion for its model
 * family. These are demonstration strings, not model output.
 */
const RESPONSES = {
  'claude-opus-4-5': [
    'The system decomposes into three planes: ingestion, inference, and control.',
    '',
    '1. Ingestion — accept batches, validate schema, and commit to a write-ahead log.',
    '2. Inference — fan out to the model pool with a deadline-aware scheduler.',
    '3. Control — expose latency, token burn, and error class on a single timeline.',
    '',
    'Failures should isolate at the plane boundary so a slow upstream never',
    'blocks the control path. Back-pressure propagates upstream; retries stay',
    'idempotent via the request key.',
  ],
  'claude-sonnet-4-5': [
    'Here is a structured summary of the request.',
    '',
    'Objective — reduce p99 completion latency below the current threshold.',
    'Constraint — the pipeline must remain replayable from its source log.',
    'Approach — partition by tenant, pre-warm the model for the top decile of',
    'traffic, and shed low-priority work during saturation.',
    '',
    'Next step: instrument the scheduler before changing the routing policy.',
  ],
  'claude-haiku-4-5': [
    'Acknowledged. Parsed the request and prepared a response.',
    '',
    'Routing to the low-latency tier. Expected first-token latency is under',
    '150 ms, with a 200K context window available for follow-up detail.',
    '',
    'Let me know if you would like the same request expanded.',
  ],
  'gpt-5.3-codex': [
    'Here is a refactor sketch for the module you referenced.',
    '',
    '```',
    'class Ingestor:',
    '    def __init__(self, pool: Pool, deadline_ms: int = 250):',
    '        self._pool = pool',
    '        self._deadline = deadline_ms',
    '',
    '    async def run(self, batch: Batch) -> Result:',
    '        async with self._pool.acquire(timeout=self._deadline) as worker:',
    '            return await worker.process(batch)',
    '```',
    '',
    'The deadline is enforced at acquisition rather than inside the worker, so',
    'an exhausted pool surfaces as back-pressure instead of a partial write.',
  ],
  'gemini-3.5-flash': [
    'Scene description (simulated):',
    '',
    'A long, low corridor of dark server cabinets receding to a single point.',
    'Thin cyan seams run vertically along each cabinet face. Volumetric light',
    'falls from overhead apertures and lands in bands across a reflective',
    'graphite floor.',
    '',
    'Two figures stand near the vanishing point, providing scale. The image is',
    'almost entirely shadow with a single cool key light and no warm fill.',
  ],
  'gemini-3.5-flash-lite': [
    'Classification: server_rack_row. Confidence 0.94.',
    '',
    'Detected — 18 cabinet fronts, 2 aisles, 1 overhead lighting run.',
    'Quality flags: minor lens flare in the upper third; no occlusion.',
  ],
  'gpt-5.2': [
    'Let me work through this carefully.',
    '',
    'The question asks for a cost function that stays stable as the token',
    'count grows. A naive linear model fails because fixed overhead is paid',
    'once but amortised across many tokens.',
    '',
    'Take the cost of a request as:',
    '',
    '  C(n) = a + b·n + c·n²',
    '',
    'where a is fixed overhead, b is the marginal token cost, and c captures',
    'the attention penalty for very long sequences. Since c dominates past',
    'the context threshold, the practical optimum sits below maximum context.',
    '',
    'Therefore: size the window to the task, not to the limit.',
  ],
  'gpt-5-nano': [
    'Short form answer: keep the working set small.',
    '',
    'A compact reasoning pass beats a long one when the question is narrow —',
    'the extra deliberation mostly re-derives what the first pass already had.',
  ],
  'text-embedding-3-small': [
    'Embedding response (simulated): a 3,072-dimension vector.',
    '',
    'Cosine similarity against the supplied corpus:',
    '  0.874 — retrieval-graph design notes',
    '  0.812 — vector index benchmarks',
    '  0.641 — unrelated reference material',
  ],
  'kimi-k2.6': [
    'Analysing the diagram and its caption together (simulated):',
    '',
    'The architecture diagram shows three planes — ingestion, inference, and',
    'control — feeding a shared observation store. The caption confirms the',
    'control plane stays read-only, so the hot path stays separate from telemetry.',
    '',
    'Flagged: the inference plane is the only writer, which keeps ordering simple.',
  ],
  'deepseek-v4-pro': [
    '## Infrastructure review',
    '',
    'The platform now fronts twelve models behind a single endpoint. Routing',
    'decides between them using capability, latency, and cost policy.',
    '',
    'Two risks remain open. First, the long-context paths are the most',
    'expensive to serve and currently share a pool with short-context work.',
    'Second, upstream saturation is visible to callers only as a retry.',
    '',
    'Both are tractable, but they should be closed before the next capacity step.',
  ],
  'glm-5.3': [
    'Coordinating the sub-agents (simulated):',
    '',
    '  [1/3] schema agent  — complete',
    '  [2/3] retrieval agent — complete',
    '  [3/3] synthesis agent — running',
    '',
    'Synthesis merges the schema and retrieval outputs into a single answer',
    'and flags the two records where the sources disagree.',
    '',
    'Final answer: the discrepancy is in the timestamp normalisation, not in',
    'the stored values — both records agree once the units are reconciled.',
  ],
};

const FALLBACK = [
  'This is a simulated response generated locally in your browser.',
  '',
  'Select a model, write a prompt, and press Run Inference to see the',
  'streaming behaviour of the demonstration playground.',
];

export function initPlayground(models) {
  const modelSelect = document.getElementById('nvPgModel');
  if (!modelSelect) return;

  const promptEl = document.getElementById('nvPgPrompt');
  const tempEl = document.getElementById('nvPgTemp');
  const tempVal = document.getElementById('nvPgTempVal');
  const tokensEl = document.getElementById('nvPgTokens');
  const tokensVal = document.getElementById('nvPgTokensVal');
  const runBtn = document.getElementById('nvPgRun');
  const resetBtn = document.getElementById('nvPgReset');
  const streamEl = document.getElementById('nvPgStream');
  const stateEl = document.getElementById('nvPgState');
  const hintEl = document.getElementById('nvPgHint');
  const latencyEl = document.getElementById('nvPgLatency');
  const promptTokensEl = document.getElementById('nvPgPromptTokens');
  const outTokensEl = document.getElementById('nvPgOutTokens');
  const costEl = document.getElementById('nvPgCost');

  models.forEach((model) => {
    const option = document.createElement('option');
    option.value = model.id;
    option.textContent = `${model.name} — ${model.family}`;
    modelSelect.appendChild(option);
  });

  /* Catalog selection syncs into the playground. */
  document.addEventListener('mycoder:model-selected', (event) => {
    const id = event.detail?.id;
    if (id && modelSelect.querySelector(`option[value="${CSS.escape(id)}"]`)) {
      modelSelect.value = id;
    }
  });

  const syncLabels = () => {
    if (tempEl && tempVal) tempVal.textContent = Number(tempEl.value).toFixed(2);
    if (tokensEl && tokensVal) tokensVal.textContent = tokensEl.value;
    if (promptEl && hintEl) {
      const len = promptEl.value.length;
      hintEl.textContent = `${len} character${len === 1 ? '' : 's'} · minimum 8`;
    }
  };

  tempEl?.addEventListener('input', syncLabels);
  tokensEl?.addEventListener('input', syncLabels);
  promptEl?.addEventListener('input', syncLabels);
  syncLabels();

  let running = false;
  let timer = null;

  const stop = () => {
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }
    running = false;
    runBtn?.classList.remove('is-loading');
    if (runBtn) {
      runBtn.innerHTML =
        'Run Inference <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M6 4l14 8-14 8z"/></svg>';
    }
  };

  const run = () => {
    if (running) return;

    const prompt = (promptEl?.value || '').trim();
    if (prompt.length < 8) {
      promptEl?.focus();
      streamEl.innerHTML =
        '<span style="color: var(--nv-amber)">Enter a prompt of at least 8 characters before running inference.</span>';
      stateEl.textContent = 'INVALID';
      return;
    }

    const model = models.find((m) => m.id === modelSelect.value) || models[0];
    const body = RESPONSES[model.id] || FALLBACK;
    const temperature = Number(tempEl?.value ?? 0.7);
    const maxTokens = Number(tokensEl?.value ?? 512);

    running = true;
    runBtn?.classList.add('is-loading');
    if (runBtn) {
      runBtn.innerHTML = '<span class="nv-spinner"></span> Streaming…';
    }
    stateEl.textContent = 'STREAMING';

    streamEl.textContent = '';
    latencyEl.textContent = '—';
    promptTokensEl.textContent = '—';
    outTokensEl.textContent = '—';
    costEl.textContent = '—';

    /* Simulated latency scales with model latency and temperature. */
    const baseLatency = parseFloat(model.latency) || 0.8;
    const latencyMs = Math.round(baseLatency * 1000 * (0.85 + temperature * 0.3));

    /* Trim the canned body to the requested token budget. */
    const maxChars = Math.max(120, Math.round(maxTokens * 2.6));
    let text = body.join('\n');
    if (text.length > maxChars) {
      text = `${text.slice(0, maxChars).trimEnd()}\n…`;
    }

    const chunks = text.match(/[\s\S]{1,7}/g) || [];

    /* First token after the simulated time-to-first-token. */
    timer = setTimeout(
      () => {
        let i = 0;

        const tick = () => {
          if (!running) return;

          const chunk = chunks[i];
          if (chunk === undefined) {
            /* Complete */
            const promptTokens = Math.round(prompt.length / 4);
            const outTokens = Math.round(text.length / 4);
            const cost =
              ((promptTokens * model.inputRate + outTokens * model.outputRate) /
                1000000) *
              1;

            latencyEl.textContent = `${latencyMs} ms`;
            promptTokensEl.textContent = String(promptTokens);
            outTokensEl.textContent = String(outTokens);
            costEl.textContent = `$${cost.toFixed(4)}`;

            stateEl.textContent = 'COMPLETE';
            stop();
            return;
          }

          streamEl.textContent += chunk;
          streamEl.scrollTop = streamEl.scrollHeight;
          i += 1;

          /* Higher temperature streams slightly faster — purely cosmetic. */
          timer = setTimeout(tick, 16 + Math.round((1.1 - temperature) * 14));
        };

        tick();
      },
      Math.min(1400, Math.round(latencyMs * 0.55))
    );
  };

  runBtn?.addEventListener('click', run);

  resetBtn?.addEventListener('click', () => {
    stop();
    if (promptEl) promptEl.value = '';
    if (tempEl) tempEl.value = '0.7';
    if (tokensEl) tokensEl.value = '512';
    if (streamEl) streamEl.textContent = '';
    if (stateEl) stateEl.textContent = 'IDLE';
    if (latencyEl) latencyEl.textContent = '—';
    if (promptTokensEl) promptTokensEl.textContent = '—';
    if (outTokensEl) outTokensEl.textContent = '—';
    if (costEl) costEl.textContent = '—';
    syncLabels();
  });

  /* Ctrl/Cmd + Enter submits. */
  promptEl?.addEventListener('keydown', (event) => {
    if ((event.metaKey || event.ctrlKey) && event.key === 'Enter') {
      event.preventDefault();
      run();
    }
  });
}
