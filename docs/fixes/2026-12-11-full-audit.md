# Полный аудит и код-ревью — план исправлений (2026-12-11)

База: `main` на коммите `7b43ae3` (сборка 147). Ветка исправлений:
`fix/full-audit-2026-12-11`.

## Как проводился аудит

- Весь репозиторий разбит на 7 частей: Services (4 части по ~22 тыс. строк),
  Views, Components/App/Models/Theme/Lint, Rust-магазин + сайт + скрипты.
- Искались только реальные дефекты: падения, гонки, обходы проверки доступа
  (AccessLevel), инъекции, утечки ресурсов, потеря данных. Стиль и
  отсутствие doc-контрактов не считались — это работа `mycoder-lint`.
- Каждая находка перепроверяется по коду перед исправлением.
- Автоматические проверки на этой машине (Linux):
  - `mycoder-store`: `cargo build` — ок, `cargo test` — 49/49 зелёные,
    `cargo clippy` — 7 мелких предупреждений стиля, ошибок нет.
  - `mycoder-platform`: `npm test` — 48/48 зелёные.
  - Swift-часть собрать и прогнать здесь нельзя: нужен macOS
    (SwiftUI/AppKit/WebKit). Swift-правки проверяются чтением кода;
    финальный прогон — `./scripts/run-tests-only.sh` и
    `swift run mycoder-lint` на Mac.

## Принципы исправлений

- Минимальная точечная правка, без попутных рефакторингов.
- У каждой изменённой или новой функции — doc-контракт
  (`Input`/`Output`/`What`/`Dependencies`), файлы ≤ 600 строк,
  baseline линтера не поднимается.
- На каждое исправление логики — регрессионный тест, где это возможно.

## План

Серьёзность: К — критично, В — высокая, С — средняя, Н — низкая.

| № | Сер. | Файл | Проблема | Статус |
|---|---|---|---|---|
| F01 | К | `Views/Components/MarkdownDocument.swift` | Таблица без ведущей `\|` (`A \| B` / `--\|--`) зацикливает парсер на главном потоке: приложение виснет при каждом открытии такого чата | исправлено |
| F02 | В | `Services/ShellCommandScanner.swift` | Сканер не понимает `\"`, `$'…'`, `<(…)`: `echo \"; python3 …; echo \"` считается одной read-only командой и выполняется без подтверждения | исправлено |
| F03 | В | `Services/WebToolAccessGate.swift` | `rg --pre`, `sort -o`/`--compress-program`, `uniq in out` считаются read-only и выполняются без подтверждения | исправлено |
| F04 | В | `Services/DestructiveCommandGuard*.swift` | `/bin/rm -rf …`, `command rm …`, табы вместо пробелов не распознаются как разрушительные | исправлено |
| F05 | В | `Services/ProjectWebToolExecutor+GitCommands.swift` | `git_push` без подтверждения принимает `branch: "+main"`, `":main"`, `remote: "--mirror"` — force-push и удаление веток | исправлено |
| F06 | В | `Services/BrowserFetchTool.swift` / `WebToolAccessGate.swift` | `browser_fetch` с `script`/`click` выполняет JS в браузере с куками пользователя без подтверждения | исправлено |
| F07 | В | `Services/SubagentRunner.swift` | Read-only субагент работает на `fullAccess` с `userApproved: true` и читает файлы вне проекта без подтверждения | исправлено |
| F08 | В | `Services/WorkerAccessPolicy.swift` | Проверка путей воркера обходится через `."".`, `//путь`, голый `cd`, `@/путь` | исправлено |
| F09 | В | `Services/WorktreeWorkerCoordinator.swift` | Параллельные воркеры одновременно применяют патчи в один checkout: на каждое слияние создаётся новый actor | исправлено |
| F10 | В | `Views/ChatPanelView+DirectOpenAI.swift` | Одобрение доступа вне проекта ожидается дважды — ход зависает навсегда | исправлено |
| F11 | В | `Views/ChatPanelView+Scroll.swift`, `+Paging.swift` | Ходы из очереди и повторные отправки не попадают в `currentTask` — «Стоп» их не останавливает | исправлено |
| F12 | В | `Services/LSPClient.swift` | После смерти LSP-сервера запись в закрытый stdin → SIGPIPE роняет приложение | исправлено |
| F13 | В | `mycoder-store/crates/api/src/routes.rs` | Стрим, прерванный клиентом или по ошибке, не тарифицируется (бесплатный инференс) | исправлено |
| F14 | В | `mycoder-store/crates/api/src/store.rs` | ID ключа — 32 бита без проверки коллизий: два ключа могут делить один баланс | исправлено |
| F15 | В | `mycoder-store/crates/api/src/payments.rs` | Airwallex: зачисление по любому событию `payment_link*`, идемпотентность по id события — двойное зачисление | исправлено |
| F16 | С | `Services/DangerousCommandAnalyzer.swift` | Проверка защищённых путей смотрит только первый `>`; `>>`, второй редирект и `tee` проходят | исправлено |
| F17 | С | `Services/BackgroundCommandCenter.swift` | `readToEnd()` в terminationHandler виснет, если потомок держит pipe (`server &`) | исправлено |
| F18 | С | `Services/DatabaseBridge.swift` | `saveMessage` (обновление + удаление частей + вставка) без транзакции — потеря частей при сбое | исправлено |
| F19 | С | `Services/DatabaseManager+Storage.swift`, `ProjectDatabaseManager+Sessions.swift` | `deleteSession` — 6–8 DELETE без транзакции, сироты при сбое | исправлено |
| F20 | С | `Services/DSMLToolCallParser.swift` | Декодирование HTML-сущностей: смещение в Character вместо UTF-16 и `&amp;` первым — порча содержимого файлов | исправлено |
| F21 | С | `Services/BrowserProcess.swift` | При выходе убивается любой процесс на порту 5390, даже чужой; гонка по `alive` | исправлено |
| F22 | С | `Services/NetworkInterceptor+RequestBuilder.swift` | Сообщение вставляется в JSON-шаблон без экранирования — невалидный JSON / инъекция полей | исправлено |
| F23 | С | `Services/WorktreeMergeService.swift` | Патч обрезается `trimmingCharacters` и снимается без `--binary` — ложные конфликты | исправлено |
| F24 | С | `Services/WorktreeService.swift` | Ветка `mycoder/<задача>` не удаляется — повторный запуск задачи падает | исправлено |
| F25 | С | `Services/ToolCallRepeatCache.swift` | Кэшируются неидемпотентные `run_command`, `wait_background`, web-инструменты и ошибки | исправлено |
| F26 | С | `Services/LSPManager.swift` | LSP-клиент кэшируется по id сервера без учёта проекта | исправлено |
| F27 | С | `Services/LSPClient.swift` | Порции stdout идут в actor через отдельные `Task` — возможен разрыв порядка и рамок Content-Length | исправлено |
| F28 | С | `Services/DatabaseManager.swift` | При сбое миграции БД остаётся на старой схеме → `try!` в SQLite.swift падает при каждом запуске | исправлено |
| F29 | С | `Services/GoalStore.swift`, `LSPRegistryManager.swift` | Ошибка декодирования → `[]` → следующее сохранение стирает все цели/реестр | исправлено |
| F30 | С | `Views/ChatPanelView+Notifications.swift` | Автоматические отправки (API, цели, spec) перетирают черновик и вложения пользователя | исправлено |
| F31 | С | `Views/Settings/LocalProvidersSettingsView.swift` | Enter в поле имени удаляет сохранённый пароль сервера | исправлено |
| F32 | С | `Views/BottomPanelView.swift` | `waitUntilExit()` на главном потоке при «Стоп» — зависание UI; «Стоп» пишет «timed out» | исправлено |
| F33 | С | `Views/GitPanelView.swift` | `git push/pull/checkout` синхронно на главном потоке | исправлено |
| F34 | С | `Views/ChatPanelView+Send.swift`, `+Scroll.swift` | Правка сообщения из очереди + смена чата теряет черновик и переносит его в другой чат | исправлено |
| F35 | С | `Views/ChatPanelView+WebChat.swift` | Повторный драйвер без `approvalBox` — кнопка «Разрешить» ничего не делает | исправлено |
| F36 | С | `Views/Settings/APIKeyListEditorView.swift` | `ForEach(indices)` + `remove(at:)` — известный крэш index out of range | исправлено |
| F37 | С | `App/AppState.swift` | `quick_check` всей БД при каждом присваивании проекта (каждый клик/обновление git) | исправлено |
| F38 | С | `App/AppState+Steps.swift` | Привязка чата к существующему проекту стирает его черновик spec-мастера и снимает выбор чата | исправлено |
| F39 | С | `Services/ProjectNamespaceTransfer.swift` | Импорт бэкапа исполняет SQL (включая триггеры) из файла архива | исправлено |
| F40 | С | `crates/api/src/routes.rs` | Потоковые чанки декодируются по отдельности — разрыв многобайтовых символов (кириллица → `�`) | исправлено |
| F41 | С | `crates/api/src/store.rs` | Обрезанная последняя строка ledger не даёт API запуститься | исправлено |
| F42 | С | `crates/api/src/payments.rs` | Stripe `async_payment_succeeded` не обрабатывается — оплата без зачисления | исправлено |
| F43 | С | `crates/catalog-sync/src/lib.rs`, `crates/site/src/pages/pricing.rs` | Пустой каталог после скрейпа записывается; страница цен паникует на `models[0]` | исправлено |
| F44 | Н | `Services/WebPromptChunker.swift` | Пустой чанк «[PART 1/N]» при сегменте размером с бюджет | исправлено |
| F45 | Н | `Services/ToolResultStore.swift` | Кэш результатов инструментов растёт без предела | исправлено |
| F46 | Н | `Services/ExpectedTaskDispatcher.swift` | `cancel()` + замена семафора → превышение `maxParallel` | исправлено |
| F47 | Н | `Services/EngineStatusCenter.swift` | Повторный `start` запускает второй браузер, первый остаётся сиротой | запланировано |
| F48 | Н | `Services/FallbackRouter+BrowserAutomation.swift` | Селектор в JS без экранирования и неверный тип результата — всегда `textarea` | запланировано |
| F49 | Н | `Services/DirectWebAPIClient.swift` | Полный текст запроса пишется в лог в release-сборке, лог без ограничения | запланировано |
| F50 | Н | `Services/CodeIndexService.swift` | Удалённые файлы помечаются stale навсегда → полная переиндексация при каждом поиске | запланировано |
| F51 | Н | `Services/BrowserProcess.swift` | `terminate()` спит до 8 с на главном actor; SIGINT вместо SIGTERM | исправлено |
| F52 | Н | `Services/ChatThumbnailCache.swift` | Устаревшая миниатюра блокирует запись новой | запланировано |
| F53 | Н | `Services/ProjectDatabaseManager+Sessions.swift` | `unarchiveSession` обновляет глобальную таблицу `sessions` вместо проектной | исправлено |
| F54 | Н | `Services/MyCoderAPIServer+Remote.swift` | `Int(skew.rounded())` падает на огромном `ts` | запланировано |
| F55 | Н | `Views/ChatPanelView+Compaction.swift` | Быстрая повторная смена модели: «A compaction is already running» | запланировано |
| F56 | Н | `App/AppState+Serve.swift`, `Models/Settings.swift` | Одна нечитаемая запись провайдера/настроек → весь список сбрасывается и перезаписывается | запланировано |
| F57 | Н | `Views/Components/ScreencastController.swift` | Сильная ссылка на self в бесконечном цикле — контроллер не освобождается | запланировано |
| F58 | Н | `App/AppState.swift` | Токен наблюдателя `.antiBrowserSessionDidStart` не сохраняется и не снимается | запланировано |
| F59 | Н | `Lint/LintRules.swift` | Правило `unchecked-sendable` принимает любое упоминание `DispatchQueue` в файле | запланировано |
| F60 | Н | `crates/site/src/pages/mod.rs` | Открытый редирект через `/\evil.example` | исправлено |
| F61 | Н | `crates/api/src/routes.rs` | Произвольные `success_url`/`cancel_url` в checkout — открытый редирект | исправлено |
| F62 | Н | `crates/api/src/store.rs` | Весь ledger в памяти, `/v1/usage` сканирует его целиком | исправлено |
| F63 | Н | `scripts/logic-harness.sh`, `scripts/test-logic.sh` | `set -e` + grep без совпадений → скрипт падает; продукт ссылается на `MyCoder` вместо `myCoder` | запланировано |
| F64 | Н | `build-app.sh` | `--bump` меняет Info.plist до сборки — повторный запуск после ошибки пропускает версию | запланировано |
| F65 | — | корень репозитория | Нет `CHANGELOG.md`; линтер `root-no-stray-files` его не разрешает | запланировано |

### Нужно решение владельца (код не меняю без вашего выбора)

| № | Файл | Вопрос |
|---|---|---|
| D1 | `crates/api/src/routes.rs`, `upstream.rs` | При `STEERING_MODEL` часть запросов тайно уходит на другую модель, а ответ подписывается запрошенной. Это вопрос честности перед клиентом: убрать подмену или раскрывать её? |
| D2 | `mycoder-platform/src/modules/order.js` | Кнопка «Купить» на сайте ничего не списывает и показывает «Оплачено» с фиктивным ключом. Подключить к реальному `/v1/checkout` или пометить как демо? |
| D3 | `crates/api/src/routes.rs` | Проверка баланса только `> 0` до запроса; баланс уходит в минус. Нужна схема резервирования средств — это решение о бизнес-логике. |
| D4 | `crates/api/src/store.rs` | `POST /v1/keys` без лимитов: нужен ли rate-limit/капча и какие пороги? |
| D5 | `Services/ProjectDatabaseManager.swift` | Идентичность проекта берётся из копируемого `namespace.txt`: копия папки делит таблицы с оригиналом. Нужна таблица владения префиксами — это изменение схемы. |
| D6 | `Lint/LintBaseline.swift` | Трещотка не ужесточается сама: после исправлений можно добавить новые нарушения до старого числа. Делать ли падение сборки при `count < allowed`? |
| D7 | `Services/ProviderAPIKeyStore.swift` | Ключи провайдеров лежат в `UserDefaults` открытым текстом. Отказ от Keychain задокументирован как решение владельца (аудит 2026-11-26), поэтому не трогаю. |

## Прогресс

| Дата | № | Что сделано |
|---|---|---|
| 2026-12-11 | — | Аудит завершён, план составлен. |
| 2026-12-11 | F01 | F01: parseTable читает заголовок и разделитель всегда и принимает строки без ведущей |; тесты MarkdownTableWithoutLeadingPipeTests. |
| 2026-12-11 | F02 | F02: ShellCommandScanner понимает \, $'…', <(…)/>(…)/=(…), отмечает незакрытую кавычку; isReadOnlyCommand при незакрытой кавычке отказывает. Тесты ShellEscapeAndAllowlistBypassTests. |
| 2026-12-11 | F03 | F03: rg --pre/--pre-glob, sort -o/--output/--compress-program, uniq in out больше не read-only. Тесты в том же файле. |
| 2026-12-11 | F04 | F04: DestructiveCommandGuard сравнивает имя исполняемого файла без каталога (/bin/rm, find -exec /bin/rm), делит токены по табам; command/exec/builtin/nohup — прозрачные префиксы. Тесты DestructiveCommandPathAndWrapperTests. |
| 2026-12-11 | F05 | F05: unsafeGitRefArgument отклоняет remote/branch с ведущими -/+, refspec с :, запрещённые git символы; проверка в git_push/pull/checkout/branch create. Тесты GitRefArgumentInjectionTests. |
| 2026-12-11 | F06 | F06: browser_fetch со script/click требует подтверждения ниже Full access и отклоняется в plan/compose; чтение страницы как раньше. Тесты BrowserFetchInteractionGateTests. |
| 2026-12-11 | F07 | F07: субагент отказывает в вызовах с путём вне проекта (WebToolAccessGate.outOfProjectPath) до выполнения с userApproved. Модульный тест не добавлен: runChild требует вызова модели; проверка — тот же outOfProjectPath, что покрыт тестами гейта. |
| 2026-12-11 | F08 | F08: граница команд воркера снимает кавычки и \ перед разбором, вырезает URL и проверяет //путь, пути после флага/@, запрещает cd/pushd без цели или с -, popd. Тесты WorkerCommandBoundaryBypassTests. |
| 2026-12-11 | F09 | F09: WorktreeWorkerCoordinator.serializedMerge выстраивает слияния в один репозиторий в очередь (цепочка Task на путь). Тест WorktreeMergeSerializationTests. |
| 2026-12-11 | F10 | F10: после ответа на карточку доступа вне проекта повторное ожидание того же одобрения пропускается (флаг approvalAlreadyAnswered). Код View, модульного теста нет; проверить на Mac сценарием «прочитать файл вне проекта → Разрешить». |
| 2026-12-11 | F11 | F11: ход из очереди и повторная отправка сохраняются в currentTask, поэтому «Стоп» их отменяет. Код View, проверить на Mac: поставить сообщение в очередь → «Стоп». |
| 2026-12-11 | F26 | Клиент LSP кэшируется по паре сервер+проект; мёртвый клиент пересоздаётся (LSPClient.isRunning). Проверить на Mac: LSPManagerTests. |
| 2026-12-11 | F27 | stdout идёт через один AsyncStream и одну задачу-насос, порядок порций сохраняется. |
| 2026-12-11 | F12 | handleTermination закрывает stdin и снимает обработчики; SIGPIPE игнорируется в AppDelegate. Заодно F26, F27. |
| 2026-12-11 | F40 | Поток режется на строки по байтам, UTF-8 декодируется только целыми строками (SseRelay); тест на разрезанную «П». |
| 2026-12-11 | F13 | При обрыве клиента поток от провайдера дочитывается до конца, usage собирается и списывается. Заодно F40. cargo test ок. |
| 2026-12-11 | F41 | Обрезанная последняя строка ledger отбрасывается при запуске, файл подрезается; сломанная строка в середине по-прежнему ошибка. Тесты. |
| 2026-12-11 | F14 | ID ключа — 128 бит, повтор существующего id исключён. Заодно F41. cargo test 47/47. |
| 2026-12-11 | F42 | Stripe checkout.session.async_payment_succeeded теперь зачисляет; идемпотентность по id сессии. Тест. |
| 2026-12-11 | F15 | Airwallex зачисляет только payment_intent.succeeded и payment_link.paid; идемпотентность по checkout_id платежа (новое поле metadata), затем по ссылке. Старые ссылки без checkout_id: дубль link/intent ещё возможен. Заодно F42. cargo test 49/49. |
| 2026-12-11 | F60 | safe_next отвергает /\host и управляющие символы. Тест. |
| 2026-12-11 | F61 | success_url/cancel_url в checkout принимаются только с того же сайта (схема, хост, порт). Заодно F60. cargo test ок. |
| 2026-12-11 | F43 | Пустой каталог не записывается синхронизацией (ошибка, старый файл остаётся) и не загружается сервером; страница цен больше не может получить пустой список. Тест. |
| 2026-12-11 | F62 | В памяти держатся только последние 100 записей каждого ключа; /v1/usage берёт их без обхода всего журнала. Баланс по-прежнему считается по всему файлу при запуске. cargo test ок. |
| 2026-12-11 | F16 | Проверяются цели всех редиректов (включая >>) и операнды tee, кавычки снимаются. Тест ProtectedRedirectTargetTests (запустить на Mac). |
| 2026-12-11 | F17 | После выхода процесса пайпы дочитываются без блокировки (только уже записанное) и закрываются. Тест BackgroundChildHoldsPipeTests (запустить на Mac). |
| 2026-12-11 | F19 | deleteSession (глобальная и проектная БД) выполняется в одной транзакции. |
| 2026-12-11 | F53 | unarchiveSession обновляет таблицу проекта <префикс>_sessions. Тест SessionDeleteAndUnarchiveTests (запустить на Mac). |
| 2026-12-11 | F18 | saveMessage пишет сообщение и его части в одной транзакции (DatabaseManager.inTransaction). Заодно F19, F53. |
| 2026-12-11 | F20 | Сущности раскрываются за один проход по строке, каждая ровно один раз. Тест HTMLEntityDecodingTests (запустить на Mac). |
| 2026-12-11 | F51 | terminate шлёт SIGTERM (terminate()) вместо SIGINT; ожидание на главном actor сокращено до 2 + 1 с. |
| 2026-12-11 | F21 | При выходе убивается только процесс с --user-data-dir нашего профиля; ответ пробы порта читается только после сигнала и под замком. Заодно F51. Тест EngineOwnershipTests (запустить на Mac). |
| 2026-12-11 | F22 | Сообщение экранируется для строки JSON перед подстановкой в JSON-шаблон. Тест RequestBodyTemplateEscapingTests (запустить на Mac). |
| 2026-12-11 | F23 | git пишет патч прямо в файл (--output) с --binary, без обрезки вывода; проверено на настоящем git: изменение с пустыми строками в конце и двоичный файл применяются. Юнит-тесты обновлены под --output. |
| 2026-12-11 | F24 | remove удаляет ветку mycoder/<имя> этого worktree (только с этим префиксом), повторный запуск задачи создаёт worktree заново. Тест в WorktreeServiceTests (запустить на Mac). |
| 2026-12-11 | F25 | Не кэшируются run_command, wait/list_background, web_fetch/search, browser_fetch, task, ask_user и любые результаты «error…». Тесты обновлены (запустить на Mac). |
| 2026-12-11 | F28 | initialize: миграции идут до индексов, каждый шаг выполняется даже после ошибки предыдущего, недостающие колонки досоздаются при каждом запуске (ensureLatestSchemaColumns идемпотентна). |
| 2026-12-11 | F29 | Нечитаемый файл целей и реестра LSP переименовывается в <имя>.unreadable-<время> до того, как следующее сохранение его перезапишет (UnreadableFileQuarantine). Тест UnreadableStoreFileTests (запустить на Mac). |
| 2026-12-11 | F34 | При смене чата правка из очереди возвращается в очередь своего чата, а отложенный черновик записывается обратно своему чату (parkQueuedEditIfLeaving). Проверить на Mac вручную: правка из очереди → смена чата → возврат. |
| 2026-12-11 | F30 | API, запуск цели и spec-промпт отправляются через sendAutomatically: черновик и вложения пользователя откладываются и возвращаются, правка из очереди уходит обратно в очередь. Заодно F34. Проверить на Mac вручную. |
| 2026-12-11 | F31 | Пароль сохраняется только если он введён; Enter в поле имени больше не стирает сохранённый пароль. |
| 2026-12-11 | F32 | «Стоп» и таймаут завершают процесс SIGTERM → SIGKILL с асинхронным ожиданием (без waitUntilExit на главном потоке); «Стоп» больше не пишет «timed out», terminationStatus читается только у завершённого процесса. |
| 2026-12-11 | F33 | Все вызовы git в панели Git (checkout, push, pull, новая ветка, обновление) выполняются в Task.detached, главный поток не блокируется. |
| 2026-12-11 | F35 | Повторный драйвер веб-чата получает тот же approvalBox, что и первый; «Разрешить» в повторе работает. |
| 2026-12-11 | F36 | Поля ключей привязаны через безопасный Binding (вне диапазона читается "" и ничего не пишется), удаление проверяет индекс. |
| 2026-12-11 | F37 | Проверка целостности БД запускается только при смене пути проекта, а не при каждом присваивании selectedWorkspace. |
| 2026-12-11 | F38 | Привязка чата к уже существующему проекту больше не стирает драфт мастера спеки и не сбрасывает выбранный чат; запись проекта в БД обновляется. Тест AppStateProjectsTests (F38), запуск на Mac. |
| 2026-12-11 | F39 | Восстановление из бэкапа больше не исполняет SQL из файла: схему строит приложение, из бэкапа копируются только строки общих колонок; FTS заполняется своими триггерами. Тест ProjectNamespaceTransferTests (F39), запуск на Mac. |
| 2026-12-11 | F44 | Чанкер больше не отправляет пустую первую часть, когда сегмент почти равен бюджету. Тест WebPromptChunkerTests (F44), запуск на Mac. |
| 2026-12-11 | F45 | Кэш результатов инструментов ограничен 32 МБ, старые записи вытесняются и при нужде перечитываются из БД. Тест ToolResultStoreTests (F45), запуск на Mac. |
| 2026-12-11 | F46 | Отменённая задача держит слот до возврата воркера; applyLimits не меняет семафор, пока есть незавершённые запуски, и каждый запуск отпускает тот же семафор, что взял. Тест ExpectedTaskDispatcherTests (F46), запуск на Mac. |
