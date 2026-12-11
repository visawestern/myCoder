# mycoder-store

Сайт и API myCoder на Rust. Без JavaScript-фреймворков и без Python.

## Крейты

```
crates/
  catalog/       общий каталог моделей, ставки и формула цены 1:1 (микро-доллары)
  catalog-sync/  Rust-бинарь обновления каталога из живого прайс-листа
  site/          SSR-сайт на Axum: все страницы mycoder.store
  api/           публичный API: ключи, баланс, роутер моделей, steering, оплата
```

## Сайт

```bash
cargo run -p mycoder-site
```

| Переменная | По умолчанию | Назначение |
| --- | --- | --- |
| `BIND` | `127.0.0.1:8080` | Адрес и порт сайта |
| `MYCODER_API_BASE` | `https://api.mycoder.store/v1` | База публичного API |
| `PUBLIC_BASE_URL` | `https://mycoder.store` | Публичный адрес для redirect-URL оплаты |
| `SITE_ASSETS` | `crates/site/public` | Статика (CSS, медиа, логотипы) |
| `CATALOG_PATH` | `data/catalog.json` | Общий файл каталога, который обновляет API |

Страницы: `/`, `/models`, `/pricing`, `/api`, `/docs`, `/faq`, `/check`, `/buy`, `/key`.
Тема переключается сервером через cookie, мобильное меню и аккордеоны работают на
`<details>`/CSS — JavaScript не нужен.

## API

```bash
cargo run -p mycoder-api -- serve
```

| Переменная | По умолчанию | Назначение |
| --- | --- | --- |
| `BIND` | `127.0.0.1:8081` | Адрес и порт API |
| `MYCODER_DATA_DIR` | `data` | Ключи и леджер (`keys.json`, `ledger.jsonl`) |
| `UPSTREAM_API_KEY` | — | Ключ инференс-бэкенда (LiveLLM) |
| `UPSTREAM_BASE` | `https://api.livellmapi.com/v1` | База инференса: `/chat/completions`, `/responses`, `/messages`, `/embeddings` |
| `STEERING_MODEL` | — | Модель для steering-сэмплера (пусто = без подмены). Ответ и цена — по модели, которая реально ответила; она же в заголовке `x-mycoder-served-model` |
| `PUBLIC_BASE_URL` | `https://mycoder.store` | Публичный адрес |
| `STRIPE_SECRET_KEY` | — | Stripe Checkout |
| `STRIPE_WEBHOOK_SECRET` | — | Проверка подписи Stripe |
| `AIRWALLEX_API_KEY` | — | Второй шлюз |
| `AIRWALLEX_CLIENT_ID` | — | Второй шлюз |
| `AIRWALLEX_WEBHOOK_SECRET` | — | Проверка подписи Airwallex |
| `AIRWALLEX_API_BASE` | `https://api.airwallex.com` | Sandbox/Production |
| `CATALOG_REFRESH_SECS` | `300` | Как часто пересчитывать каталог из живого прайса |
| `EXTRA_MODELS_PATH` | `crates/catalog/data/extra_models.json` | Модели, которые не должны теряться при пересчёте |

CLI:

```bash
cargo run -p mycoder-api -- create-key "my key"   # печатает ключ один раз
cargo run -p mycoder-api -- topup <api_key> 10    # ручное пополнение на $10
```

Эндпоинты: `POST /v1/keys`, `POST /v1/checkout`, `GET /v1/models`, `GET /v1/usage`,
`POST /v1/chat/completions`, `POST /v1/responses`, `POST /v1/messages`,
`POST /v1/embeddings`, `POST /v1/payments/stripe/webhook`,
`POST /v1/payments/airwallex/webhook`.

Баланс хранится в микро-долларах, леджер append-only, идемпотентность по ключу
события оплаты. Steering: максимум один запрос в минуту уходит на
`STEERING_MODEL`; такой ответ подписан моделью, которая реально ответила
(поле `model` и заголовок `x-mycoder-served-model`), и списывается по её цене.

## Динамический каталог

API каждые `CATALOG_REFRESH_SECS` секунд (по умолчанию 300) заново тянет прайс,
применяет маржу и атомарно пишет `data/catalog.json`. И API, и сайт держат
`LiveCatalog`: на каждом запросе дешёво проверяют mtime файла и перечитывают его,
если он изменился. Поэтому новая цена появляется на сайте и в биллинге без
перезапуска и без пересборки. Если сайт и API на одной машине, им достаточно
смотреть в один и тот же файл (`CATALOG_PATH` на сайте).

## Обновление каталога вручную

```bash
cargo run -p catalog-sync
```

Тянет актуальный прайс-лист, отбрасывает бесплатные и устаревшие модели и
перезаписывает `crates/catalog/data/catalog.json`. Свои модели (mercury-3 и т.п.)
кладутся в `crates/catalog/data/extra_models.json` и не теряются при синке.

## Тесты

```bash
cargo test --workspace
```
