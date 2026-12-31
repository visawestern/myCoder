# МиКодер (myCoder) — Техническое задание (ТЗ)

**Актуальная граница (19.12.2026):** специализированные OpenCode, Ollama и модели через веб-чат сняты с поддержки. Упоминания ниже описывают прежние версии, а не задания на восстановление. Прямые API, вручную заданные совместимые адреса, старые чаты и обычные веб-инструменты не снимаются. [Решение и статусы](docs/audit/myCoder-improvement-book.html).

> **Актуальная редакция.** Этот документ является каноническим техническим заданием на продукт myCoder.
> Он описывает возможности продукта по всем активностям и заменяет разрозненные исторические отчёты
> (исторические планы и отчёты лежат в `docs/archive/` и требованиями не являются).
>
> Код ориентир — `README.md`, `docs/FEATURE_REGISTRY.md`, `docs/FEATURE_SPREADSHEET.csv`,
> `docs/activity-checklists/`. Статусы `PASS / PARTIAL / MISSING / FUTURE` ведутся в
> `docs/FEATURE_SPREADSHEET.csv` и не дублируются здесь.

- Дата: 2026-12-20
- Платформа: macOS 26+ (SwiftUI / AppKit), Xcode с SDK macOS 26 и его toolchain Swift 6.x;
  манифест `swift-tools-version: 6.0`. В режиме Swift 6 собираются 14 целей.
  В Swift 5 остались MyCoderServices, MyCoderUI,
  MyCoderServicesTests и myCoderTests (пункт 4.1).
- Лицензия: MIT
- Версия сборки: `CFBundleShortVersionString`/`CFBundleVersion` в `myCoder/Resources/Info.plist`
  (`./build-app.sh --bump` меняет их явно, поэтому номер здесь не дублируется).

---

## 1. Назначение и концепция

**myCoder** — бесплатный, независимый, open-source AI-кодинг-воркспейс для macOS. Продукт сочетает:

- AI-чат с streaming-ответами, Markdown-рендером, tool-calls, изображениями, файлами и Plan-вопросами;
- проектную историю (SQLite), Git-операции, терминал с гейтами безопасности;
- настройку прямых API, включая совместимые серверы по явному адресу; самостоятельный протокол ACP не входит в решение об удалении;
- skills, MCP- и LSP-серверы, плагины, slash-команды, FTS5-поиск, статистику использования, 10 языков локализации;
- локальный HTTP API для скриптов на `127.0.0.1:8766`; порт переопределяется `MYCODER_API_PORT`, доступа из сети к этому слушателю нет.

**Концепция качества:** нет намеренных заглушек. Неполные функции явно помечаются
`PARTIAL`/`MISSING`/`FUTURE` в каноническом реестре, а не маскируются статусом `PASS`.

---

## 2. Нефункциональные требования

| Требование | Описание |
|---|---|
| Платформа | macOS 26+, нативный SwiftUI/AppKit |
| Сборка | `swift build` или `./build-app.sh` для упаковки приложения. Ключи `--incremental` (экспериментальный профиль x86_64), `--with-tests`, `--universal` и `--bump` описаны в [README](README.md). Подпись проверяется отдельно командой `codesign --verify --deep --strict myCoder.app`. |
| Тесты | `./scripts/run-tests-only.sh` (изменённые тестовые модули; `--all` — весь автоматический набор), `./scripts/test-parallel.sh` (полный параллельный автоматический набор), `./scripts/run-manual-tests.sh` (все включённые ручные тесты). Один ручной набор — через единственный фильтр SwiftPM с именем модуля и набора; дополнительный `--filter` к раннеру расширяет выборку. |
| Стандарты | `swift run mycoder-lint` без новых нарушений, `python3 scripts/lint_ratchet.py --check`; правила — `docs/CODING_STANDARDS.md`; полная приёмка на Mac — `./scripts/local-ci.sh`, GitHub Actions не требуются |
| Хранилище | Одна база SQLite с WAL — `~/.mycoder/mycoder.db` (решение владельца 14.11.2026 «база одна»). Таблицы каждого проекта (история, история запросов, undo, память) — в ней же под префиксом пространства имён (`ProjectTableNamespace`); файлы `<project>/.mycoder/project.db` больше не создаются и не читаются |
| Безопасность | Гейты AccessLevel; `run_command` ограничен; экранирование shell-аргументов; катастрофические команды блокирует `DestructiveCommandGuard`, рискованные — смысловая проверка внутренней моделью с отказом при недоступности модели. Ключи провайдеров хранятся в настройках приложения (UserDefaults). Локальный API требует отдельный токен доступа и проверяет его до обработки запроса. |
| Локализация | 10 языков (en, ru, es, fr, de, zh, ja, ko, pt, ar) |
| Факты | `python3 scripts/gen_project_facts.py --write` обновляет [счётчики и граф целей](docs/project-facts.json), строку README и таблицу архитектуры ниже. `--check` сверяет граф точно, счётчики с допуском ±5%; это не результат прогона тестов. |
| Приватность | Локальное хранилище по умолчанию; провайдерские данные — только при подключении |

---

## 3. Архитектура

```
myCoder/
  Sources/
    Core/               доменные модели, настройки, чистые правила и протоколы
    Storage/            SQLite-хранилище, миграции, индексы и поиск
    ServicesLayer/      провайдеры, инструменты, движок хода, гейты безопасности
    ServicesExecution/  фоновые команды, защита shell-команд, concurrency-примитивы
    ServicesLogging/    журналы генерации, консоль чата и аудит хранилища
    UILayer/            SwiftUI-экраны, состояние приложения и API-мост
    AppEntry/           точка входа приложения
  Resources/            Info.plist, иконки и ресурсы бандла
  Lint/                 линтер стандартов (`mycoder-lint`)
  CoreTests/ StorageTests/ ServicesExecutionTests/ ServicesLoggingTests/
  ServicesTests/ LintTests/ Tests/      автоматические тесты по модулям
  ManualTests/          системные и живые тесты (только вручную)
  TestSupport/          общие тестовые помощники (Common, Storage)
```

Источник графа — [`Package.swift`](Package.swift). Ниже полная конфигурация пакета
без ограничения `MYCODER_SCOPED_TEST_TARGET`. SQLite.swift берётся из
[локальной закреплённой копии](vendor/SQLite.swift/README.md), а не скачивается при сборке.

<!-- project-architecture:start -->
| Цель | Тип SwiftPM | Каталог | Прямые зависимости |
|---|---|---|---|
| `MyCoderCore` | `target` | `myCoder/Sources/Core` | — |
| `MyCoderStorage` | `target` | `myCoder/Sources/Storage` | `SQLite (SQLite.swift)`, `MyCoderCore` |
| `MyCoderServicesLogging` | `target` | `myCoder/Sources/ServicesLogging` | `MyCoderCore`, `MyCoderStorage` |
| `MyCoderServicesExecution` | `target` | `myCoder/Sources/ServicesExecution` | `MyCoderCore`, `MyCoderStorage` |
| `MyCoderServices` | `target` | `myCoder/Sources/ServicesLayer` | `MyCoderCore`, `MyCoderStorage`, `MyCoderServicesExecution`, `MyCoderServicesLogging` |
| `MyCoderUI` | `target` | `myCoder/Sources/UILayer` | `MyCoderCore`, `MyCoderStorage`, `MyCoderServices`, `MyCoderServicesExecution`, `MyCoderServicesLogging` |
| `myCoder` | `executableTarget` | `myCoder/Sources/AppEntry` | `MyCoderCore`, `MyCoderStorage`, `MyCoderServices`, `MyCoderServicesExecution`, `MyCoderServicesLogging`, `MyCoderUI` |
| `MyCoderLint` | `executableTarget` | `myCoder/Lint` | — |
| `MyCoderTestSupport` | `target` | `myCoder/TestSupport/Common` | — |
| `MyCoderStorageTestSupport` | `target` | `myCoder/TestSupport/Storage` | `MyCoderCore`, `MyCoderStorage` |
| `MyCoderCoreTests` | `testTarget` | `myCoder/CoreTests` | `MyCoderCore`, `MyCoderTestSupport` |
| `MyCoderStorageTests` | `testTarget` | `myCoder/StorageTests` | `SQLite (SQLite.swift)`, `MyCoderCore`, `MyCoderStorage`, `MyCoderTestSupport`, `MyCoderStorageTestSupport` |
| `MyCoderServicesLoggingTests` | `testTarget` | `myCoder/ServicesLoggingTests` | `MyCoderCore`, `MyCoderStorage`, `MyCoderServicesLogging`, `MyCoderTestSupport` |
| `MyCoderServicesExecutionTests` | `testTarget` | `myCoder/ServicesExecutionTests` | `MyCoderCore`, `MyCoderStorage`, `MyCoderServicesExecution`, `MyCoderTestSupport` |
| `MyCoderPassiveServicesTests` | `testTarget` | `myCoder/PassiveServicesTests` | `MyCoderCore`, `MyCoderStorage`, `MyCoderServices`, `MyCoderTestSupport` |
| `MyCoderServicesTests` | `testTarget` | `myCoder/ServicesTests` | `SQLite (SQLite.swift)`, `MyCoderCore`, `MyCoderStorage`, `MyCoderServices`, `MyCoderServicesExecution`, `MyCoderServicesLogging`, `MyCoderTestSupport`, `MyCoderStorageTestSupport` |
| `MyCoderLintTests` | `testTarget` | `myCoder/LintTests` | `MyCoderLint` |
| `MyCoderPassiveUITests` | `testTarget` | `myCoder/PassiveUITests` | `MyCoderCore`, `MyCoderStorage`, `MyCoderServices`, `MyCoderUI`, `MyCoderTestSupport` |
| `myCoderTests` | `testTarget` | `myCoder/Tests` | `myCoder`, `MyCoderCore`, `MyCoderStorage`, `MyCoderServices`, `MyCoderServicesExecution`, `MyCoderServicesLogging`, `MyCoderUI`, `MyCoderTestSupport`, `MyCoderStorageTestSupport` |
| `myCoderManualTests` | `testTarget` | `myCoder/ManualTests` | `myCoder`, `MyCoderCore`, `MyCoderStorage`, `MyCoderServices`, `MyCoderUI` |
<!-- project-architecture:end -->

Ключевые сервисы:
- `TurnEngine` ведёт ход прямого API, включая вызовы инструментов, ожидание
  повторов и публикацию событий. `TurnDelivery` собирает запрос,
  `TurnToolContract` определяет доступные инструменты.
- `DirectChatClient` / `DirectChatStreamer` / `SSEClient` — прямые API и их стримы; нативный
  function calling, где провайдер его поддерживает.
- `WebToolProtocolEmulator` — текстовый tool-протокол для моделей без нативных инструментов:
  парсинг ```` ```tool ```` JSON и XML `<tool_call>`, преамбула, валидация/безопасность.
- `TurnContextCompiler` / `TurnContextPlanningService` — сборка контекста хода: план →
  кандидаты → фрагменты кода → бюджет.
- Исторический `WebChatDriver` удалён; веб-сайт модели больше не является транспортом чата.
- `DatabaseBridge` / `DatabaseManager` / `ProjectDatabaseManager` — маршрутизация и персистентность
  в единой базе.
- `ProjectWebToolExecutor` — исполнение инструментов (read/grep/glob/edit/git/todo/task).
- `DestructiveCommandGuard` — блокировка катастрофических shell-команд.
- `MarkdownText` — лёгкий Markdown-рендер (блоки, inline, таблицы, код, списки).
- `MyCoderAPIServer` — локальный HTTP API приложения.

Правило размера модуля: каждый исходный файл — не более 600 строк. Крупные
модули разделены на файл-класс и файлы-расширения по доменам (`AppState` +
`AppState+…`, `ChatPanelView` + `ChatPanelView+…`, `MyCoderAPIServer` +
`MyCoderAPIServer+…`), а тесты-инспекторы читают семейство файлов целиком,
поэтому разбиение не прячет код от проверок. Ограничение закреплено
храповиком `ModuleSizeRatchetTests`.

---

## 4. Активности и возможности

> Нумерация активностей соответствует `docs/activity-checklists/`.

### 4.1. Оболочка приложения и навигация (`01-app-shell`, `02-sidebar`)

- Рабочие области (workspaces), задачи, архив, уведомления, поиск по сессиям/проектам.
- Flows: открытие/создание проекта, маршрутизация сессии проекта, восстановление после перезапуска.
- Верхняя панель, task-header, статус-бар, окно нового проекта.
- macOS-команды (меню), оверлеи, restore и роутинг окон.

### 4.2. Чат (`03-chat`, `06-web-chat`, `34-web-providers-chat-input`, `44-chat-and-web-agent-boundaries`)

- Ввод и отправка сообщений, streaming-ответы, Markdown-рендер, файловые вложения, изображения, Plan-вопросы.
- Архивные сценарии `06-web-chat` и `34-web-providers-chat-input` относились к веб-моделям. Они сняты, а не заменены автоматическим выбором другого API.
- **Tool-call протокол:** распознавание и ```` ```tool ```` JSON и XML `<tool_call>…<arg_key>…<arg_value>`.
  Алиасы инструментов (`execute_command` → `run_command` и т.п.) регистронезависимы.
- Обработка tool-результатов, лимиты итераций, Stop/Restart.
- **Разметка сообщений:**
  - Заголовки, списки (маркеры нумерованных списков — пурпурные), цитаты, inline-код.
  - **Таблицы** — рендер markdown-таблиц (шапка + зебра-строки + вертикальные разделители).
  - **Кодовые блоки** — шапка с языком и кнопкой копирования всего блока.
  - **Thinking-спойлер** — reasoning пурпурным; во время стрима показывается полностью, после
    завершения сворачивается в 4 строки, раскрытие по клику.
  - **Tool-inspector** — компактные шаги инструментов слева, детали аргументов/результата справа.

### 4.3. Правая панель: Git и прогресс (`03-right-panel`)

- Git-статус, ветки (создание/переключение), commit, push/pull/publish, review-флоу.
- Прогресс операций. Бесплатный маршрут «myCoder Auto Free» снят (раунд 6), «Premium» —
  только стиль кнопок и диалогов Git.

### 4.4. Нижняя панель: терминал и Git (`04-bottom-panel`, `09-shell-status`, `58-shell-status-audit`)

- Terminal и Git-вкладки, команды, остановка, история, изменения.
- Гейт AccessLevel: `run_command` ограничен, bounded execution. Катастрофические команды блокирует жёсткая эвристика, рискованные проходят смысловую проверку внутренней модели; без вердикта не выполняются.

### 4.5. Настройки (`05-settings`, `04-settings-providers`, `05-web-login`, `24-model-parameters`)

- 12 видимых вкладок Settings (`SettingsTab.visibleCases`): General, Code preview, Providers
  (в неё влиты настройки модели), Skills, MCP Servers, LSP Servers, Plugins, Commands,
  Indexing, Agent, Storage, Usage.
- Настройки активных прямых API, в том числе локальных совместимых серверов. Встроенных адаптеров OpenCode и Ollama нет.
- Вход в веб-модель, поиск моделей на сайте и выбор браузерного аккаунта сняты. Личные сохранённые записи не удаляются при запуске приложения.
- Экспорт/импорт конфигурации, резервные копии.

### 4.6. Верхняя панель, task-header, статус-бар, проект (`06-topbar…`, `08-project-session`)

- Top bar, task header, статус-бар, окно нового проекта.
- Маршрутизация проектной сессии и хранилища (`45-history-provider-project-routing`).

### 4.7. MCP, навыки, каталоги (`07-mimo-auto`, `18-skills-management`, `19-mcp-management`)

- Каталог/установка/управление skills и MCP-серверов, слэш-команды.

### 4.8. Индексация, поиск, использование (`15-indexing`, `26-file-index-logic`, `27-fsevents-watcher`, `17-usage-costs`, `36-usage-screen`, `37-cost-per-model`)

- Проектная файловая индексация + FSEvents-наблюдатель, FTS5-поиск по сообщениям.
- Статистика использования и стоимости по моделям.

### 4.9. Хранилище, резервное копирование, откат (`16-storage-backup-cleanup`, `29-project-delete`, `45-…routing`, `48-…boundaries`)

- WAL, проверка заголовка и открытие базы только на чтение при выборе проекта.
  Это не полноценная проверка целостности SQLite. При ошибке можно выбрать восстановление
  из имеющейся резервной копии. Есть проектные копии, снимки перед миграциями,
  отмена операций и история запросов.
- Delete-флоу проектов, честный размер базы с учётом `-wal`/`-shm`.

### 4.10. Веб-транспорты, браузер, captcha, отправка (`05-web-login`, `20-browser-transport`, `21-captcha-display`, `23-send-button`, `40-verified-browser-send`, `41-serve-send-feedback`)

- Единственный браузерный движок — AntiBrowser (CDP + REST): страница показывается кастом (screencast), встроенного WebKit нет.
- Историческая проверка отправки сообщения модели по chat-id в URL снята. Обычные инструменты чтения страниц не зависят от неё.
- Отображение captcha, интерактивный мост.

---

## 5. Архив: формат системного промпта снятого веб-агента (не восстанавливать)

Промпт эмулирует OpenCode-структуру: роль → «environment» (рабочая директория, git-репо, дата) →
политика инструментов → формат вызова (JSON-блок и XML) → список инструментов → обработка
разбитых больших сообщений (`[PART x/N]` / `[FINAL PART N/N]`).

---

## 6. Дорожная карта улучшений (запланировано / реализуется)

> Эти пункты являются приоритетом развития продукта. Статусы `✅ в коде` / `📋 запланировано`.
>
> **Доставка списка инструментов модели** — `✅`: `TurnDelivery` кладёт в запрос хода
> преамбулу `WebToolProtocolEmulator.systemPreamble` со списком инструментов и окружением
> (для моделей без нативного function calling) или нативные схемы инструментов. Без этого
> API-модели отвечают «у меня нет доступа к файлам».
>
> **Каталог бесплатных моделей (Auto Free)** — снят (раунд 6 «Remove Auto Free»):
> `isEligibleFreeModel` и доверенный список `-free`-маршрутов удалены из кода.
>
> Исторические статусы следующих трёх пунктов относятся к прежней версии. С 19.12.2026 они сняты как требования, а данные остаются архивными.
>
> **Сохранение моделей веб-провайдера** — `✅`: `WebProviderStore.sanitize` больше не
> пропускает ручные модели через DOM-валидатор и не сносит выбранную модель при пустом
> списке — данные пользователя сохраняются.
>
> **Вход веб-провайдера** — `✅` (11.11.2026): подтверждается живой проверкой вкладки
> (`WebLoginVerificationLogic`: cookie авторизации + отсутствие экрана входа), в конфиге
> хранится только `loginConfirmedAt`. Файлы `cookies.json`/`session.json` больше не
> создаются — сессию хранит постоянный профиль AntiBrowser. Встроенный WebKit удалён
> полностью.
>
> **Обнаружение моделей веб-провайдера** — `✅` (11.11.2026): основной путь — селекторы
> каталога `web_providers_catalog.json`. Если сайт сменил разметку и селекторы не нашли
> меню, `WebModelLLMDiscovery` снимает видимый DOM через REST-мост и передаёт его
> внутренней модели `mercury-3` со строгим JSON-контрактом; ответ проходит ту же проверку
> названий (`WebModelListParser`). Пустой DOM, недоступная модель или ответ без имён дают
> честный отказ, а не выдуманный список. При работающих селекторах внутренняя модель не
> вызывается.

| # | Улучшение | Статус |
|---|---|---|
| C | Отрисовка diff'ов (+/− подсветка) в сообщениях | ✅ в коде |
| G | Чеклист прогресса текущей цели в шапке (`HeaderGoalProgressLogic`) | ✅ в коде |
| J | Рендер чекбоксов задач `- [ ]`/`- [x]` | ✅ в коде |
| K | Подсветка синтаксиса в блоках кода (токены) | ✅ в коде |
| L | Кнопки-действия под ссылками/цитатами | ✅ в коде |
| A/B | Контекстный поиск/автопоиск по проекту перед ответом (`TurnContextCompiler`) | ✅ в коде |
| E | Повторный запуск по ошибке (подхват сборки/тестов) | 📋 |
| D | Список изменённых файлов с откатом/диффом (есть чип отката с отчётом и диффами — `RollbackChipView`) | 📋 частично |
| I | Сжатие/суммаризация длинного контекста (`/compact` и автоматически около лимита окна) | ✅ в коде |

---

## 7. Критерий качества

```text
/goal → code-based user stories → canonical spreadsheet → real/error testing
→ fix logistics and UX → repeat every behavior → devil's-advocate review
```

Каждый новый раунд проверяется как минимум на: сборка без предупреждений (`swift build`),
линт без новых нарушений (`swift run mycoder-lint`), зелёные автоматические тесты
(`./scripts/run-tests-only.sh --all`), актуальные факты (`python3 scripts/gen_project_facts.py --check`),
актуализация реестра (`FEATURE_SPREADSHEET.csv`) и обновление данного ТЗ.

Для полной приёмки на Mac запустите `./scripts/local-ci.sh` на чистой копии с
доступным первым родителем проверяемого коммита. Ключ `--plan` только показывает
план. Приёмку подтверждает сохранённый полный отчёт `PASS <SHA>` по точной
ревизии, а не выборочный прогон. GitHub Actions и правило защиты ветки для этой
приёмки не требуются.
