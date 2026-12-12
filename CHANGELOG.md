# Changelog

Все заметные изменения проекта записываются в этот файл.
Формат основан на [Keep a Changelog](https://keepachangelog.com/ru/1.1.0/).
Подробный план и ход исправлений — в `docs/fixes/`.

## [Unreleased]

### Добавлено

- `CHANGELOG.md` в корне репозитория; линтер `root-no-stray-files` его разрешает (F65).
- `docs/fixes/` — датированные планы исправлений с ходом работ.

### Исправлено

#### Окно чата и панель ввода (2026-12-12)

План и ход: `docs/fixes/2026-12-12-chat-window.md`.

- C1: следование за низом гасло от сдвигов раскладки LazyVStack; теперь его выключает только жест пользователя, и переход к последнему сообщению больше не срывается
- C2: рост ленты и поля ввода уводил низ из вида; лента прижимается к низу синхронно, без таймеров
- C3: сравнение строк хэшировало весь текст и картинки на каждом чанке стрима — главный источник тормозов; теперь сравнение по полям
- C4: каждый тик скролла перерисовывал панель чата
- C5: кэш markdown был мал для ленты на всю сессию, прокрутка назад заново парсила текст
- C6: изменение кадра строки гоняло весь конвейер ленты
- C7: появление строки состояния меняло высоту композера и двигало чат
- C8: раскрытие панели цели вставлялось в композер и двигало чат; теперь карточка поверх
- C9: навигатор во время стрима утягивало обратно вниз, активный пункт мигал
- W1: весь чат держался в памяти; теперь окно последних сообщений, старые страницы подгружаются при прокрутке вверх без сдвига ленты, при возврате вниз окно снова срезается
- S1: каждая дельта стрима перебирала все сообщения всех чатов
- S2: каждая дельта стрима перерисовывала весь чат; теперь не чаще 30 раз в секунду, низ ленты стоит на месте
- F1: раскрытая панель шагов сборки контекста (и карточка цели) ложилась вниз на поле ввода; теперь открывается вверх поверх чата
- F2: широкое содержимое центра раздвигало окно, и сайдбары уезжали за край экрана; центр теперь сжимается и обрезается внутри себя
- F3: граф кода часто не собирался: новые и изменённые файлы не попадали в граф, а запрос на русском не находил символов; теперь граф догоняет файловый индекс, ищет по символам и файлам кандидатов, а шаг панели показывает настоящую ошибку
- F4: фоновые задачи запускались, когда модель просила, и ломали порядок шагов (сборки и тесты уходили в фон); теперь в фон идут только серверы и вотчеры, сборки и тесты всегда синхронно; директива оркестратора, продолжающая текущую работу или с неизвестными файлами, не уходит в параллельного воркера
- F5: шаг «Состояние задачи» был жёлтым на первом ходе каждого нового чата
- F6: молчащая внутренняя модель держала ход до 30 минут; теперь после 5 минут тишины или пустого ответа включается следующая модель списка, затем повторный проход по списку
- F7: автоответ оркестратора шёл молча; теперь в ленте видно «внутренняя модель думает» (с моделью и попыткой), а после ответа — спойлер с рассуждением модели

Полный аудит от 2026-12-11 (`docs/fixes/2026-12-11-full-audit.md`). В каждом пункте указана ошибка, которая устранена.

#### Критичные

- F01, `Views/Components/MarkdownDocument.swift`: Таблица без ведущей `|` (`A | B` / `--|--`) зацикливает парсер на главном потоке: приложение виснет при каждом открытии такого чата

#### Высокая серьёзность

- F02, `Services/ShellCommandScanner.swift`: Сканер не понимает `\"`, `$'…'`, `<(…)`: `echo \"; python3 …; echo \"` считается одной read-only командой и выполняется без подтверждения
- F03, `Services/WebToolAccessGate.swift`: `rg --pre`, `sort -o`/`--compress-program`, `uniq in out` считаются read-only и выполняются без подтверждения
- F04, `Services/DestructiveCommandGuard*.swift`: `/bin/rm -rf …`, `command rm …`, табы вместо пробелов не распознаются как разрушительные
- F05, `Services/ProjectWebToolExecutor+GitCommands.swift`: `git_push` без подтверждения принимает `branch: "+main"`, `":main"`, `remote: "--mirror"` — force-push и удаление веток
- F06, `Services/BrowserFetchTool.swift` / `WebToolAccessGate.swift`: `browser_fetch` с `script`/`click` выполняет JS в браузере с куками пользователя без подтверждения
- F07, `Services/SubagentRunner.swift`: Read-only субагент работает на `fullAccess` с `userApproved: true` и читает файлы вне проекта без подтверждения
- F08, `Services/WorkerAccessPolicy.swift`: Проверка путей воркера обходится через `."".`, `//путь`, голый `cd`, `@/путь`
- F09, `Services/WorktreeWorkerCoordinator.swift`: Параллельные воркеры одновременно применяют патчи в один checkout: на каждое слияние создаётся новый actor
- F10, `Views/ChatPanelView+DirectOpenAI.swift`: Одобрение доступа вне проекта ожидается дважды — ход зависает навсегда
- F11, `Views/ChatPanelView+Scroll.swift`, `+Paging.swift`: Ходы из очереди и повторные отправки не попадают в `currentTask` — «Стоп» их не останавливает
- F12, `Services/LSPClient.swift`: После смерти LSP-сервера запись в закрытый stdin → SIGPIPE роняет приложение
- F13, `mycoder-store/crates/api/src/routes.rs`: Стрим, прерванный клиентом или по ошибке, не тарифицируется (бесплатный инференс)
- F14, `mycoder-store/crates/api/src/store.rs`: ID ключа — 32 бита без проверки коллизий: два ключа могут делить один баланс
- F15, `mycoder-store/crates/api/src/payments.rs`: Airwallex: зачисление по любому событию `payment_link*`, идемпотентность по id события — двойное зачисление

#### Средняя серьёзность

- F16, `Services/DangerousCommandAnalyzer.swift`: Проверка защищённых путей смотрит только первый `>`; `>>`, второй редирект и `tee` проходят
- F17, `Services/BackgroundCommandCenter.swift`: `readToEnd()` в terminationHandler виснет, если потомок держит pipe (`server &`)
- F18, `Services/DatabaseBridge.swift`: `saveMessage` (обновление + удаление частей + вставка) без транзакции — потеря частей при сбое
- F19, `Services/DatabaseManager+Storage.swift`, `ProjectDatabaseManager+Sessions.swift`: `deleteSession` — 6–8 DELETE без транзакции, сироты при сбое
- F20, `Services/DSMLToolCallParser.swift`: Декодирование HTML-сущностей: смещение в Character вместо UTF-16 и `&amp;` первым — порча содержимого файлов
- F21, `Services/BrowserProcess.swift`: При выходе убивается любой процесс на порту 5390, даже чужой; гонка по `alive`
- F22, `Services/NetworkInterceptor+RequestBuilder.swift`: Сообщение вставляется в JSON-шаблон без экранирования — невалидный JSON / инъекция полей
- F23, `Services/WorktreeMergeService.swift`: Патч обрезается `trimmingCharacters` и снимается без `--binary` — ложные конфликты
- F24, `Services/WorktreeService.swift`: Ветка `mycoder/<задача>` не удаляется — повторный запуск задачи падает
- F25, `Services/ToolCallRepeatCache.swift`: Кэшируются неидемпотентные `run_command`, `wait_background`, web-инструменты и ошибки
- F26, `Services/LSPManager.swift`: LSP-клиент кэшируется по id сервера без учёта проекта
- F27, `Services/LSPClient.swift`: Порции stdout идут в actor через отдельные `Task` — возможен разрыв порядка и рамок Content-Length
- F28, `Services/DatabaseManager.swift`: При сбое миграции БД остаётся на старой схеме → `try!` в SQLite.swift падает при каждом запуске
- F29, `Services/GoalStore.swift`, `LSPRegistryManager.swift`: Ошибка декодирования → `[]` → следующее сохранение стирает все цели/реестр
- F30, `Views/ChatPanelView+Notifications.swift`: Автоматические отправки (API, цели, spec) перетирают черновик и вложения пользователя
- F31, `Views/Settings/LocalProvidersSettingsView.swift`: Enter в поле имени удаляет сохранённый пароль сервера
- F32, `Views/BottomPanelView.swift`: `waitUntilExit()` на главном потоке при «Стоп» — зависание UI; «Стоп» пишет «timed out»
- F33, `Views/GitPanelView.swift`: `git push/pull/checkout` синхронно на главном потоке
- F34, `Views/ChatPanelView+Send.swift`, `+Scroll.swift`: Правка сообщения из очереди + смена чата теряет черновик и переносит его в другой чат
- F35, `Views/ChatPanelView+WebChat.swift`: Повторный драйвер без `approvalBox` — кнопка «Разрешить» ничего не делает
- F36, `Views/Settings/APIKeyListEditorView.swift`: `ForEach(indices)` + `remove(at:)` — известный крэш index out of range
- F37, `App/AppState.swift`: `quick_check` всей БД при каждом присваивании проекта (каждый клик/обновление git)
- F38, `App/AppState+Steps.swift`: Привязка чата к существующему проекту стирает его черновик spec-мастера и снимает выбор чата
- F39, `Services/ProjectNamespaceTransfer.swift`: Импорт бэкапа исполняет SQL (включая триггеры) из файла архива
- F40, `crates/api/src/routes.rs`: Потоковые чанки декодируются по отдельности — разрыв многобайтовых символов (кириллица → `�`)
- F41, `crates/api/src/store.rs`: Обрезанная последняя строка ledger не даёт API запуститься
- F42, `crates/api/src/payments.rs`: Stripe `async_payment_succeeded` не обрабатывается — оплата без зачисления
- F43, `crates/catalog-sync/src/lib.rs`, `crates/site/src/pages/pricing.rs`: Пустой каталог после скрейпа записывается; страница цен паникует на `models[0]`

#### Низкая серьёзность

- F44, `Services/WebPromptChunker.swift`: Пустой чанк «[PART 1/N]» при сегменте размером с бюджет
- F45, `Services/ToolResultStore.swift`: Кэш результатов инструментов растёт без предела
- F46, `Services/ExpectedTaskDispatcher.swift`: `cancel()` + замена семафора → превышение `maxParallel`
- F47, `Services/EngineStatusCenter.swift`: Повторный `start` запускает второй браузер, первый остаётся сиротой
- F48, `Services/FallbackRouter+BrowserAutomation.swift`: Селектор в JS без экранирования и неверный тип результата — всегда `textarea`
- F49, `Services/DirectWebAPIClient.swift`: Полный текст запроса пишется в лог в release-сборке, лог без ограничения
- F50, `Services/CodeIndexService.swift`: Удалённые файлы помечаются stale навсегда → полная переиндексация при каждом поиске
- F51, `Services/BrowserProcess.swift`: `terminate()` спит до 8 с на главном actor; SIGINT вместо SIGTERM
- F52, `Services/ChatThumbnailCache.swift`: Устаревшая миниатюра блокирует запись новой
- F53, `Services/ProjectDatabaseManager+Sessions.swift`: `unarchiveSession` обновляет глобальную таблицу `sessions` вместо проектной
- F54, `Services/MyCoderAPIServer+Remote.swift`: `Int(skew.rounded())` падает на огромном `ts`
- F55, `Views/ChatPanelView+Compaction.swift`: Быстрая повторная смена модели: «A compaction is already running»
- F56, `App/AppState+Serve.swift`, `Models/Settings.swift`: Одна нечитаемая запись провайдера/настроек → весь список сбрасывается и перезаписывается
- F57, `Views/Components/ScreencastController.swift`: Сильная ссылка на self в бесконечном цикле — контроллер не освобождается
- F58, `App/AppState.swift`: Токен наблюдателя `.antiBrowserSessionDidStart` не сохраняется и не снимается
- F59, `Lint/LintRules.swift`: Правило `unchecked-sendable` принимает любое упоминание `DispatchQueue` в файле
- F60, `crates/site/src/pages/mod.rs`: Открытый редирект через `/\evil.example`
- F61, `crates/api/src/routes.rs`: Произвольные `success_url`/`cancel_url` в checkout — открытый редирект
- F62, `crates/api/src/store.rs`: Весь ledger в памяти, `/v1/usage` сканирует его целиком
- F63, `scripts/logic-harness.sh`, `scripts/test-logic.sh`: `set -e` + grep без совпадений → скрипт падает; продукт ссылается на `MyCoder` вместо `myCoder`
- F64, `build-app.sh`: `--bump` меняет Info.plist до сборки — повторный запуск после ошибки пропускает версию

### Изменено (вопросы владельца D1–D7)

- D1: при `STEERING_MODEL` ответ больше не подписывается запрошенной моделью: в нём и в заголовке `x-mycoder-served-model` стоит модель, которая реально ответила, и списание идёт по её цене.
- D2: Виджет заказа на сайте платформы больше не изображает оплату: подписи «демо», «Would cost», пример ключа mc_demo_ вместо поддельного mc_live_.
- D3: Баланс больше не уходит глубоко в минус: запрос, который баланс не покрывает в худшем случае (промпт + max_tokens), получает 402 до вызова модели.
- D4: Выдача ключей POST /v1/keys ограничена 30 в минуту на весь сервис, чтобы цикл не мог забить хранилище ключей.
- D5: Копия папки проекта больше не делит таблицы с оригиналом: маркер namespace.txt хранит путь, и копия получает свой namespace (переименование его сохраняет).
- D6: Трещотка линтера ужесточается сама: исправленные нарушения опускают baseline, и вернуть их до старого числа нельзя.
- D7: Комментарий хранилища ключей провайдеров честно описывает хранение в UserDefaults открытым текстом; Keychain не вводился по решению владельца.
