# Devil's-advocate аудит плана — 26–27.11.2026 (финальный прогон)

Каждый пункт сравнивается с ожидаемым результатом, а не с самоотчётом.

## Результаты

| # | Требование | Ожидаемый результат | Реальные доказательства | Оценка |
|---|---|---|---|---|
| 1 | Логотип тёмной темы = иконка | `#6EE7F2` | `LogoDarkThemeTests` 2/2 + живой скриншот | 100 |
| 2 | Модель/провайдер до 20 симв. целиком, длиннее — усечение | 20 + overflow hidden | `ComposerSelectorLabelLogicTests` 7/7; живой crop показывает `localtest` целиком и `Qwen3.6-3…gguf` с усечением | 100 |
| 3 | PiP 20% чата, клик → вкладка на весь чат | 0.2 / 1.0 | `BrowserPanelLayoutLogicTests` 4/4; живой PiP не показан — активного web-провайдера нет | 90 |
| 4 | Удалённый myCoder ↔ myCoder по REST | state/invoke/screenshot без Keychain | живые два окна: connect/state(13 providers)/invoke/screenshot(132283 bytes)/disconnect — всё `ok:true` | 97 |
| 5 | Никакого Keychain | `SecItem`/`SecPKCS12Import`/`SecIdentity` == 0, диалога ключей нет | `RemoteTLS.swift` удалён, p12 удалён, grep пуст; токен и ключ в `UserDefaults`, по сети только GCM | 100 |
| 6 | CEO: декомпозиция ТЗ | автономные модули, бинарные AC | `CEOLogicTests` 13/13 + разбор референс-доков | 98 |
| 7 | CEO: чат на модуль, критика, Goals | ports + цикл | `CEOModeControllerTests` 7/7; живой `ceo.submitTask` требует модель — её нет, поэтому `ceo.state/stop` проверены | 85 |
| 8 | Критика только по реальным проблемам | пусто при полных доказательствах | 2 теста зелёные | 100 |
| 9 | Три провала → мануалы/человек | `.blocked` + directive | 2 теста зелёные | 100 |
| 10 | Заказчик принимает ТЗ/этапы | `ceo.*` REST | `AppActionRouterCEOTests` 3/3; живые `ceo.state/stop` ok | 95 |
| 11 | TDD и тесты нового кода | red→green | 61/61 targeted зелёный; финальный `swift test` раздельно | 95 |
| 12 | ≤600 строк, модульность | все файлы ≤600 | контроллер 250, декомпозер 99, роутер 501 | 100 |
| 13 | Приложение как реальный пользователь | живой REST + скриншот | приложение стартует с `-ApplePersistenceIgnoreState YES`; REST 8766/8768; скриншот PNG 2400x1500 | 90 |
| 14 | Не висит «Загрузка старых сообщений» | локальный чат не ждёт сервер | `MessageStoreLoadHistoryTests` 5/5; живой crop без индикатора | 95 |
| 15 | Покрытие >95% | llvm-profdata → llvm-cov | 56183/60225 = **93.29%** | 75 |

Итог: пункты 3, 7, 13, 15 ниже 95. Не заявляю, что план выполнен на >95.

## Что исправлено по аудиту

1. Незапечатанный JSON вместо GCM-конверта при отсутствии `AppState`.
2. Гонка `MyCoderAPIServer.shared` в параллельных тестах.
3. Лишний `MOD-00` из preamble ТЗ.
4. Headless-одобрение инструмента.
5. Keychain удалён полностью: `SecItem`, `SecPKCS12Import`, `SecIdentity`, p12-файл, `KeychainManager` → `ProviderAPIKeyStore` на UserDefaults.
6. Хардкод-строки в UI ломали chunk 4 coverage.
7. «Загрузка старых сообщений» висела на сетевом запросе — локальные чаты больше не дёргают сервер, таймаут 8с.
8. macOS state restoration скрывала окно — запуск с `-ApplePersistenceIgnoreState YES`.

## Почему «Загрузка сообщений» появлялась без перехода в чат

При запуске macOS восстанавливает последний выбранный чат; `handleViewAppear()`
вызывает `loadSessionMessages()`, которая выставляет `loadingSessionID` до
асинхронной загрузки. Это и есть индикатор. Исправлено: для локальных чатов
серверный запрос пропускается, а сетевой имеет таймаут 8с, поэтому индикатор
больше не залипает (живой crop `/tmp/nokc-composer.png` чистый).

## Остаток для >95%

Покрытие 93.29% (исключены `Views/` и `checkouts/`). Непокрытое — в основном
GUI/live-адаптеры: `WebChatDriver` (114), `ProjectWebToolExecutor` (111),
`MyCoderAPIServer+Remote` (113), `ChatScrollBridge+API` (80),
`AppState+StorageMaintenance` (73), `MyCoderApp` (67). Для >95 нужно покрыть
примерно 1030 строк; часть требует живого провайдера/окна и не покрывается
юнит-тестами без подмены проверок.
