/**
 * myCoder — API access registration form.
 *
 * Validation and the success state happen entirely in the browser. No data
 * is transmitted, stored, or sent anywhere.
 */

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[a-z]{2,}$/i;

const RULES = {
  nvName: {
    validate: (value) => value.trim().length >= 2,
    message: 'Enter your name.',
  },
  nvEmail: {
    validate: (value) => EMAIL_RE.test(value.trim()),
    message: 'Enter a valid work email address.',
  },
  nvCompany: {
    validate: (value) => value.trim().length >= 2,
    message: 'Enter your company name.',
  },
  nvWorkload: {
    validate: (value) => value.trim().length > 0,
    message: 'Choose a workload type.',
  },
  nvVolume: {
    validate: (value) => value.trim().length > 0,
    message: 'Choose an expected token range.',
  },
};

export function initAccessForm() {
  const form = document.getElementById('nvAccessForm');
  if (!form) return;

  const status = document.getElementById('nvFormStatus');
  const submitBtn = document.getElementById('nvSubmitBtn');

  const setError = (id, show) => {
    const field = document.getElementById(id);
    const error = form.querySelector(`[data-error-for="${id}"]`);
    if (!field) return;

    field.classList.toggle('is-invalid', show);
    field.classList.toggle('is-valid', !show);
    field.setAttribute('aria-invalid', show ? 'true' : 'false');

    if (error) {
      error.classList.toggle('is-visible', show);
      const text = error.querySelector('.nv-field__error-text');
      if (text && RULES[id]) text.textContent = RULES[id].message;
    }
  };

  const validateField = (id) => {
    const field = document.getElementById(id);
    const rule = RULES[id];
    if (!field || !rule) return true;

    const ok = rule.validate(field.value);
    setError(id, !ok);
    return ok;
  };

  /* Validate a field once it has been touched. */
  Object.keys(RULES).forEach((id) => {
    const field = document.getElementById(id);
    if (!field) return;

    field.addEventListener('blur', () => validateField(id));
    field.addEventListener('change', () => validateField(id));
    field.addEventListener('input', () => {
      /* Clear an existing error as soon as the value becomes valid. */
      if (field.classList.contains('is-invalid')) validateField(id);
    });
  });

  const showStatus = (kind, title, message) => {
    if (!status) return;
    const icon =
      kind === 'ok'
        ? '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="M20 6L9 17l-5-5"/></svg>'
        : '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 8v5M12 16h.01"/></svg>';

    status.className = `nv-form__status nv-form__status--${kind} is-visible`;
    status.innerHTML = `${icon}<div><strong>${title}</strong>${message}</div>`;
  };

  form.addEventListener('submit', (event) => {
    event.preventDefault();

    /* Validate every field; focus the first failure. */
    let firstInvalid = null;
    let valid = true;

    Object.keys(RULES).forEach((id) => {
      const ok = validateField(id);
      if (!ok && !firstInvalid) firstInvalid = id;
      if (!ok) valid = false;
    });

    if (!valid) {
      showStatus(
        'err',
        'Request not sent',
        'Some required fields need attention. Correct the highlighted entries and try again.'
      );
      if (firstInvalid) document.getElementById(firstInvalid)?.focus();
      return;
    }

    /* Simulated submission delay — this is a front-end demonstration. */
    submitBtn?.classList.add('is-loading');
    if (submitBtn) {
      submitBtn.innerHTML = '<span class="nv-spinner"></span> Submitting…';
    }
    status?.classList.remove('is-visible');

    window.setTimeout(() => {
      submitBtn?.classList.remove('is-loading');
      if (submitBtn) {
        submitBtn.innerHTML =
          'Request Received <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M20 6L9 17l-5-5"/></svg>';
      }

      const name = document.getElementById('nvName')?.value.trim().split(' ')[0] || 'there';
      showStatus(
        'ok',
        'Request received',
        `Thank you, ${name}. Your request has been validated locally and a sandbox key has been reserved for the ${document
          .getElementById('nvWorkload')
          ?.selectedOptions[0]?.textContent.toLowerCase() || 'selected'} workload. ` +
          'This is a demonstration — no key was actually issued and nothing left your browser.'
      );

      form.reset();
      Object.keys(RULES).forEach((id) => {
        const field = document.getElementById(id);
        field?.classList.remove('is-valid', 'is-invalid');
      });
    }, 1200);
  });
}
