# Обновление библиотек — 19.11.2026

## 1. Что сделано

Подключён **Ubuntu Pro (free personal)**, включены `esm-apps`, `esm-infra`, `livepatch`.
Аккаунт: `winpeisam@gmail.com`.

Затем `apt-get upgrade` — 26 пакетов:

| Пакет | Было | Стало |
|---|---|---|
| ffmpeg | `7:6.1.1-3ubuntu5` | `7:6.1.1-3ubuntu5+esm15` |
| libavcodec60 / libavformat60 / libavfilter9 / libavutil58 / libavdevice60 / libpostproc57 / libswscale7 / libswresample4 | `7:6.1.1-3ubuntu5` | `7:6.1.1-3ubuntu5+esm15` |
| libass9 | `1:0.17.1-2build1` | `1:0.17.1-2ubuntu0.1~esm1` |
| libsrt1.5-gnutls | `1.5.3-1build2` | `1.5.3-1ubuntu0.1~esm1` |
| libzvbi0t64 / libzvbi-common | `0.2.42-2` | `0.2.42-2ubuntu0.24.04.1~esm1` |
| libcjson1 | `1.7.17-1` | `1.7.17-1ubuntu0.1~esm3` |
| libmbedcrypto7t64 | `2.28.8-1` | `2.28.8-1ubuntu0.1~esm1` |
| libgstreamer1.0-0 | `1.24.2-1ubuntu0.1` | `1.24.2-1ubuntu0.2` (noble-security) |
| nodejs | `22.23.4-1nodesource1` | `22.23.5-1nodesource1` |
| mesa-* / alsa-ucm-conf / needrestart | — | обновлены |

`pft-webapp` перезапущен после обновления Node. Сайт, админка и API проверены: 200 / 200 / 401.

`apt autoremove`: удалять нечего — осиротевших библиотек не появилось, потому что ffmpeg обновлён
в той же ветке и с теми же soname.

### Проверка пайплайна

Реальные команды из `CompressedAudio` / `VoiceReference` / `silero_editorial`:

```bash
ffmpeg -i in.wav -vn -map_metadata -1 -ac 1 -ar 24000 \
  -codec:a libmp3lame -b:a 96k -write_xing 1 -id3v2_version 3 -f mp3 out.mp3   # OK
ffmpeg -i in.wav -af "rubberband=tempo=0.85" ...                                # OK
ffmpeg -i in.wav -af "atempo=0.9" ...                                           # OK
```

`ffprobe` подтвердил валидный MP3, длительность 2.064 с.

---

## 2. Почему НЕ ставили PPA ffmpeg7

| Аргумент | Факт |
|---|---|
| «Свежий 7.1.1» | собран **05.03.2025**, 89 недель без обновлений |
| Ветка 7.1 | последний релиз **7.1.5** (20.06.2026) — 4 пропущенных security-релиза |
| Текущий upstream | **9.0.2** (18.09.2026) |
| Статус | «untrusted PPA», сборка частного лица |
| Риск для нас | неизвестно, включён ли `librubberband` — от него зависит замедление речи |

Итог: смена одного набора CVE на другой + потеря автоматических обновлений.
Canonical даёт пропатченный ffmpeg в штатном репозитории — это и выбрано.

---

## 3. Как обновляться дальше

```bash
apt-get update && apt-get upgrade
pro security-status          # должно быть 0 pending
```

Никаких PPA, никаких ручных сборок. `esm-apps` покрывает universe (ffmpeg, libass, libsrt,
libzvbi и остальное) до 2034 года.

---

## 4. Открытые пункты

### 4.1. Reboot выполнен — 19.11.2026, 06:01 UTC

```
работает:   6.8.0-149-generic
```

После перезагрузки проверено: `nginx`, `php8.4-fpm`, `pft-webapp`, `pft-queue`, `fail2ban` —
все `active`; сайт отдаёт 200; ALPN по-прежнему только `http/1.1` (HTTP/2 не вернулся).

### 4.2. Laravel — обновлён 19.11.2026, 06:13 UTC

| Пакет | Было | Стало |
|---|---|---|
| laravel/framework | v13.35.0 | **v13.43.0** |
| guzzlehttp/guzzle | 8.2.0 | 8.5.2 |
| symfony/yaml (dev) | v8.1.8 | v8.1.11 |
| league/commonmark | 2.10.3 | 2.10.7 |
| laravel/serializable-closure | v2.1.0 | v2.2.0 |
| laravel/prompts (dev) | v0.3.24 | v0.3.27 |

Закрыты: CVE-2026-128083 (Task Output Injection в `Concurrency`) и CVE-2026-123792
(quadratic YAML parse). `composer audit --locked --no-dev` → **advisories нет**.

Порядок был такой (на будущее):

```bash
# 1. локально, в репозитории
cd api
composer update laravel/framework symfony/yaml --with-dependencies
php artisan test

# 2. на сервере — только install из lock, никакого update
cd /var/www/hotpattaya.rest/api
COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --prefer-dist --optimize-autoloader
composer check-platform-reqs --no-dev
php artisan optimize:clear
systemctl restart php8.4-fpm pft-queue
```

`composer update` на сервере **не запускать** — `composer.lock` разойдётся с репозиторием.

Побочный эффект: `--no-dev` убрал из прода `vendor/phpunit`, `vendor/fakerphp` и прочие
dev-пакеты. Раньше они там лежали (vendor был 79 МБ, стал 48 МБ). Рантайм их не использует,
но `php artisan test` на проде теперь не запустится — тесты гоняются локально.

#### Тесты до и после

Прогон `php artisan test`: 896 тестов, 887 прошли, 9 падают.

Эти 9 падений **были до обновления**. Проверено откатом: старый lock (v13.35.0) +
`composer install` → те же 9 падений с теми же сообщениями. Причина — расхождение
контента витрины с ожиданиями тестов (`MODEL_REVIEWED` vs
`ASSISTANT_CORRECTED_AWAITING_READ_ONLY_REVIEW`, старая версия сказки про Мурку,
`lift-one-corner` вместо числа). К фреймворку отношения не имеют.

Отдельно: `RELEASE.md`, строка 13, прямо говорит, что два теста возрастного ревью
«остаются открытыми». То есть это известный долг, а не регрессия.

#### Откат Laravel

```bash
B=/root/api-backups/20261119061221
cd /var/www/hotpattaya.rest/api

# вернуть lock
cp "$B/composer.lock" "$B/composer.json" .
rm -rf vendor
tar xzf "$B/vendor.tar.gz"

php artisan optimize:clear
systemctl restart php8.4-fpm pft-queue
```

Бэкап: `/root/api-backups/20261119061221/` — старые `composer.json`, `composer.lock`,
`vendor.tar.gz` (13 МБ) и `bootstrap/cache`. Миграции не запускались, схема БД не менялась.

### 4.3. npm

`npm audit --omit=dev` в `web-app`: **0 уязвимостей**.

---

## 5. Откат

Список версий до обновления: `/root/pkg-versions-before-20261119.txt`

Старые .deb, если ещё в кэше:

```bash
ls /var/cache/apt/archives/ffmpeg_*.deb
apt-get install --allow-downgrades ffmpeg=7:6.1.1-3ubuntu5 \
  libavcodec60=7:6.1.1-3ubuntu5 libavformat60=7:6.1.1-3ubuntu5
```

Если кэш очищен — старая версия недоступна в репозитории, откат только через
`/root/pkg-versions-before-20261119.txt` и снапшот провайдера.
