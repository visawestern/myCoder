/**
 * myCoder — pricing plan cards.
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

const CHECK =
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M20 6L9 17l-5-5"/></svg>';

export function initPricing(plans) {
  const host = document.getElementById('nvPlans');
  if (!host) return;

  plans.forEach((plan) => {
    const card = document.createElement('article');
    card.className = `nv-plan${plan.featured ? ' nv-plan--featured' : ''}`;

    card.innerHTML = `
      ${plan.featured ? '<span class="nv-plan__flag">Most selected</span>' : ''}
      <h3 class="nv-plan__name">${escapeHtml(plan.name)}</h3>
      <p class="nv-plan__audience">${escapeHtml(plan.audience)}</p>
      <div class="nv-plan__price">
        <span class="nv-plan__amount">${escapeHtml(plan.amount)}</span>
        <span class="nv-plan__unit">${escapeHtml(plan.unit)}</span>
      </div>
      <p class="nv-plan__note">${escapeHtml(plan.note)}</p>
      <ul class="nv-plan__features">
        ${plan.features
          .map(
            (feature) =>
              `<li class="nv-plan__feature">${CHECK}<span>${escapeHtml(feature)}</span></li>`
          )
          .join('')}
      </ul>
      <a class="nv-btn ${plan.featured ? 'nv-btn--primary' : 'nv-btn--ghost'} nv-plan__cta" href="#/access">
        ${escapeHtml(plan.cta)}
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true">
          <path d="M5 12h14M13 6l6 6-6 6"/>
        </svg>
      </a>
    `;

    host.appendChild(card);
  });
}
