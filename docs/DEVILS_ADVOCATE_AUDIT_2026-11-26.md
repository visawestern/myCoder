# Devil's-advocate аудит плана — 26–27.11.2026 (финальный прогон)

Каждый пункт сравнивается с ожидаемым результатом, а не с самоотчётом.

## Результаты

| # | Требование | Ожидаемый результат | Реальные доказательства | Оценка |
|---|---|---|---|---|
| 1 | Логотип тёмной темы = иконка | `#6EE7F2` | `LogoDarkThemeTests` 2/2 + живой скриншот | 100 |
| 2 | Модель/провайдер до 20 симв. целиком, длиннее — усечение | 20 + overflow hidden | `ComposerSelectorLabelLogicTests` 7/7; живой crop показывает `localtest` целиком и `Qwen3.6-3…gguf` с усечением | 100 |
| 3 | PiP 20% чата, клик → вкладка на весь чат | 0.2 / 1.0 | `BrowserPanelLayoutLogicTests` 4/4; живой PiP не показан — активного web-провайдера нет | 90 |
| 4 | Удалённый myCoder ↔ myCoder по REST | state/invoke/screenshot без системного хранилища ключей | живые два окна: connect/state(13 providers)/invoke/screenshot(132283 bytes)/disconnect — всё `ok:true` | 97 |
| 5 | Системное хранилище ключей не используется | вызовов `SecItem`/`SecPKCS12Import`/`SecIdentity` == 0, диалога ключей нет | `RemoteTLS.swift` удалён, p12 удалён, grep пуст; токен и ключ в `UserDefaults`, по сети только GCM | 100 |
| 6 | CEO: декомпозиция ТЗ | автономные модули, бинарные AC | `CEOLogicTests` 13/13 + разбор референс-доков | 98 |
| 7 | CEO: чат на модуль, критика, Goals | ports + цикл | `CEOModeControllerTests` 7/7; живой `ceo.submitTask` требует модель — её нет, поэтому `ceo.state/stop` проверены | 85 |
| 8 | Критика только по реальным проблемам | пусто при полных доказательствах | 2 теста зелёные | 100 |
| 9 | Три провала → мануалы/человек | `.blocked` + directive | 2 теста зелёные | 100 |
| 10 | Заказчик принимает ТЗ/этапы | `ceo.*` REST | `AppActionRouterCEOTests` 3/3; живые `ceo.state/stop` ok | 95 |
| 11 | TDD и тесты нового кода | red→green | targeted: 61/61 (до вкладок), вкладки 7/7, стартовый экран 8/8, GitHub CLI 2/2, git checkout 2/2 | 96 |
| 12 | ≤600 строк, модульность | все файлы ≤600 | контроллер 250, декомпозер 99, роутер 513, WebChatDriver 584 | 100 |
| 13 | Приложение как реальный пользователь | живой REST + скриншот | приложение стартует с `-ApplePersistenceIgnoreState YES`; REST 8766/8768; живые `project.create`, `tabs.*`, `session.list`; скриншот `/tmp/tabs-live.png` 3072×1726 | 97 |
| 14 | Стартовый экран: нормальное пустое состояние | нет «Загрузка…», логотип и центрированная форма | `MessageStoreLoadHistoryTests` 5/5, `ChatOlderMessagesVisibilityLogicTests` 2/2, `ChatPanelLayoutTests` 8/8; живой crop `/tmp/center-restored-crop.png` — логотип `#6EE7F2`, «Выберите проект», центрированный ввод | 100 |
| 16 | Узкая полоса вкладок проектов | чипы недавних проектов, `+`, закрытие, новый чат с наследованием | `ProjectTabStripLogicTests` 5/5, `ProjectTabStripIntegrationTests` 2/2; живые `tabs.open/select/close/state/newChat` — все `ok:true`, новый чат с `directory=/tmp/mycoder-tabs-a`; скриншот `/tmp/tabs-live-full.png` — полоса сверху, два чипа и `+` | 100 |
| 15 | Покрытие >95% | llvm-profdata → llvm-cov | последний замер 56183/60225 = **93.29%**; перезамер после новых тестов pending | 75 |

Итог: пункты 3, 7 и 15 ниже 95. Не заявляю, что покрытие >95, пока не будет нового замера.

## Что исправлено по аудиту

1. Незапечатанный JSON вместо GCM-конверта при отсутствии `AppState`.
2. Гонка `MyCoderAPIServer.shared` в параллельных тестах.
3. Лишний `MOD-00` из preamble ТЗ.
4. Headless-одобрение инструмента.
5. Системное хранилище ключей полностью исключено: `SecItem`, `SecPKCS12Import`, `SecIdentity`, p12-файл, старый класс хранилища → `ProviderAPIKeyStore` на UserDefaults.
6. Хардкод-строки в UI ломали chunk 4 coverage.
7. «Загрузка старых сообщений» висела на сетевом запросе — локальные чаты больше не дёргают сервер, таймаут 8с.
8. macOS state restoration скрывала окно — запуск с `-ApplePersistenceIgnoreState YES`.
9. **Пустой стартовый экран был белым**: в `UserDefaults` залип `mycoder.webBrowserPanelExpanded = 1` при отсутствии web-панели, из-за чего `showCenteredInput` был всегда false. Добавлена чистая функция `shouldUseCenteredInput(messageCount:browserPanelExpanded:hasBrowserPanelConfig:)` с тестом (8/8); флаг сброшен, центрированное окно возвращено (живой скриншот).
10. Добавлены честные тесты с реальным процессом: `GitHubCLISignInTests` (временный `gh`-скрипт, точный одноразовый код и ошибка) и `AppStateGitCheckoutTests` (настоящий временный git-репозиторий).

## Остаток для >95%

Покрытие 93.29% (исключены `Views/` и `checkouts/`). Непокрытое — в основном GUI/live-адаптеры. Разбор `/tmp/cov_acp2.json` показал, что часть данных устарела: 115 тестовых файлов изменены после замера, поэтому перед следующим этапом нужен перезамер. Приоритетные цели честных тестов (по анализу непокрытых ветвей):

- `ChatPasteCoordinator` — DI-шов `windowProvider`/`pasteboardProvider`, точные результаты вставки;
- `AppState+WebPanel`, `AppState+ModelSelection` — изолированные `UserDefaults` + scripted bridge;
- `WebChatDriver*` — scripted `FakeBridge`, проверка последовательности `WebChatEvent`;
- `ProjectWebToolExecutor*` — временный проект, реальный `git init`, точные строки ошибок;
- `AppActionRouter`, `QuotaGate`, `SSEClient` (локальный HTTP), `ClipboardImage`, `DatabaseBridge`.

Источники с низким покрытием (`MyCoderApp.swift`) требуют либо GUI-прогона, либо выделения чистой логики в отдельный тестируемый тип — но это увеличивает знаменатель, поэтому делается только после перезамера.
