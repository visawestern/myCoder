/* Lazily refreshes the catalog prices in place.
   Progressive enhancement: without JavaScript the server-rendered rates
   stay exactly as they were. A loader is shown while the rates load, and a
   changed value flashes once so a price move is visible, not silent. */
(function () {
  'use strict';
  var items = document.querySelectorAll('[data-model]');
  if (!items.length) return;
  var status = document.querySelector('[data-price-status]');

  /* Same formatting as the Rust `format_rate`: six decimals, trailing
     zeros trimmed down to at least two. */
  function rate(usd) {
    var text = Number(usd).toFixed(6);
    if (text.indexOf('.') !== -1) {
      while (text.charAt(text.length - 1) === '0' && text.split('.')[1].length > 2) {
        text = text.slice(0, -1);
      }
    }
    return '$' + text;
  }

  function setText(node, text) {
    if (!node || node.textContent === text) return false;
    node.textContent = text;
    node.classList.add('is-flash');
    setTimeout(function () { node.classList.remove('is-flash'); }, 1200);
    return true;
  }

  function refresh() {
    if (status) {
      status.classList.add('is-loading');
      status.textContent = 'Обновляем цены…';
    }
    fetch('/api/prices.json', { cache: 'no-store' })
      .then(function (response) {
        if (!response.ok) throw new Error(String(response.status));
        return response.json();
      })
      .then(function (data) {
        var changed = 0;
        items.forEach(function (item) {
          var model = data.models[item.getAttribute('data-model')];
          if (!model) return;
          item.querySelectorAll('[data-spec]').forEach(function (dd) {
            var value = model[dd.getAttribute('data-spec')];
            if (value === null || value === undefined) return;
            if (setText(dd, rate(value) + ' / 1M')) changed++;
          });
          var pair = item.querySelector('[data-price-pair]');
          if (pair) {
            var text = rate(model.input) + ' in / ' + rate(model.output) + ' out';
            if (setText(pair, text)) changed++;
          }
        });
        if (status) {
          status.textContent = 'Цены актуальны · ' + new Date().toLocaleTimeString() +
            (changed ? ' · обновлено ' + changed : '');
        }
      })
      .catch(function () {
        if (status) status.textContent = 'Не удалось обновить цены · показаны цены на момент открытия';
      })
      .then(function () {
        if (status) status.classList.remove('is-loading');
      });
  }

  refresh();
  setInterval(refresh, 30000);
})();
