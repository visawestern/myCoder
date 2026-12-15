# План разделения myCoder на независимые модули (2026-12-14)

Запрос владельца 2026-12-14: «сделай план разделения на стандалон модули
ядра и остальных компонентов, чтобы они могли быть независимо
оттестированы, аудированы и скомпилированы, а не тянули за собой все
перепроверки».

Документ уточняет черновик `2026-12-14-modularization.md` (раунды 0–4)
цифрами по реальным ссылкам между файлами, а не только по импортам.
**Перестройку не начинал: жду одобрения плана.**

## 1. Что сейчас

`Package.swift`:

| Таргет | Тип | Что внутри |
|---|---|---|
| `myCoder` | executable | весь `myCoder/Sources` (875 файлов), SQLite.swift, ресурсы `Resources` |
| `MyCoderLint` | executable | линтер (`swift run mycoder-lint`) |
| `myCoderTests` | test | 951 файл, `@testable import myCoder` |
| `myCoderManualTests` | test | ручные сюиты |

Любая правка любого файла меняет интерфейс одного большого модуля, и
Swift перекомпилирует все 951 тестовый файл. Отдельно проверить «только
ядро» сейчас нельзя.

## 2. Граф зависимостей (по ссылкам на типы)

Посчитано статически: какой файл упоминает тип, объявленный в другом
файле (приблизительно, по именам; окончательно решает компилятор).

Связи по папкам вниз (правильные): `Views→Services` 1234,
`App→Services` 263, `Services→Models` 299.

Связи вверх (мешают резать):

| Откуда → куда | Что тянет |
|---|---|
| Models → Services | `ClipboardImage` (AppKit), `ToolResultMeta`, локализация (`L`, `AppLanguage`), `ModelRole`/роутинг, `ModelCallParameters`, `UsageCapture`, `PlanItem`, `MessagePartsBuilder` и др. — в основном чистые типы, просто лежат не в той папке |
| Services → App | `AppState` в 13 файлах (`AppEventBus`, `MyCoderAPIServer`, `AppActionRouter*`, `SpecWizardSessionStore`), `ProjectCreationMode` (объявлен в `MyCoderApp.swift`) |
| Services → Views | `MarkdownAttributedStringBuilder` и `MessageContentSegment` (объявлены в `Views/Components`, нужны `MessageStore`, `RenderedPairBuilder`, `RenderedMessageStore`, `MyCoderAPIServer`), `ModelSortOrder`, `ModelDropdownItem`, `TitlebarTabsLogic`, `SidebarAttentionNotification` и др. |
| Services → Theme | `CodeDisplaySettings`, `CodePalette`, `CodeTokenKind` (`Theme/CodeTheme.swift`) |
| Views → App | `AppState` |

Главная находка: **`MyCoderAPIServer.appendLog`** (73 вызова в 31
файле) — простой файловый лог, но живёт в классе API-сервера, который
знает `AppState`. Из-за него почти любая логика «зависит от всего
приложения». Второе и третье — `ClipboardImage` (данные + AppKit в
одном файле) и `ToolResultMeta` (структура лежит в файле хранилища с
SQLite).

## 3. Слои и размеры (после трёх швов из раздела 4)

```
myCoder (executable: @main, AppDelegate)
   │
MyCoderUI        Views + Theme + AppState + склейка UI      ~291 файл
   │
MyCoderServices  сеть, модели, оркестратор, инструменты     ~113
   │
MyCoderStorage   SQLite: DatabaseManager, Project*, индексы  ~48
   │
MyCoderCore      модели данных и чистая логика (Foundation)  ~423
```

Зависимости только вниз. Цифры — из статического анализа; файлы на
границе компилятор может передвинуть на слой выше.

| Модуль | Файлов | Импорты | Тестовых файлов, которым хватает модуля |
|---|---|---|---|
| MyCoderCore | ~423 (Models 27, Services 395, Views 2) | Foundation, Combine, CryptoKit, os | ~440 |
| MyCoderStorage | ~48 | + SQLite | ~56 |
| MyCoderServices | ~113 | + Network | ~195 |
| MyCoderUI | ~291 (Views 170, App 35, Theme 4, Services ~80) | SwiftUI, AppKit | ~260 |

Почти половина тестов (≈440 из 951) после разделения компилируется
против одного Core, без SQLite, сети и UI.

Что в каком слое (основное):

- **Core**: `Message`, `ChatSession`, `Project`, модели ролей и
  роутинга, локализация, парсеры вызовов инструментов
  (`WebToolProtocolEmulator`, `DSMLToolCallParser`, Qwen-диалект),
  защита команд (`DestructiveCommandGuard`, `ShellCommandScanner`,
  `GitToolPolicy`), все `*Logic`-файлы без UI, каталоги ресурсов
  (`PromptArchiveModels`, `ModelMetadataCatalog`,
  `AgentResourceCatalog`, `WebProviderCatalog`) вместе с папкой
  `Resources`.
- **Storage**: `DatabaseManager*`, `ProjectDatabaseManager*`,
  `ProjectTodoStore`, `ProjectSnapshotManager`, `ProjectFileIndexStore`,
  `CodeIndexStore`/`CodeIndexService`, `ProjectNamespaceTransfer`,
  `ProjectBackupLogic`, `ToolResultStore`, `UndoRedoManager`,
  `PromptArchiveStore`, `Rollback*`.
- **Services**: `DirectChatClient`/`Streamer`, `ModelProxyRotation`,
  `WebChatDriver*`, `WebModelDiscovery*`, `ProjectWebToolExecutor*`,
  `ProjectShellRunner`, `TurnContextCompiler*`, `DatabaseBridge*`,
  оркестратор (`Orchestrator*`, `SubagentRunner`, `RoleToolLoop`,
  `RoutedTurnService`, `TaskLedger*`), `Worktree*`, `SpecPlannerService`.
- **UI**: `Views/*`, `Theme/*`, `App/*` кроме `@main`, и склейка из
  `Services`, которая держит `AppState` или AppKit/SwiftUI:
  `MessageStore*`, `RenderedMessageStore`, `RenderedPairBuilder`,
  `RenderedTextViewPool`, `ChatScrollBridge*`, `AppActionRouter*`,
  `MyCoderAPIServer*`, `AppEventBus`, `ToolApprovalCenter`,
  `ScreenshotsStore`, `CodeSyntaxHighlighter*`.

## 4. Швы, которые надо разрезать первыми

Небольшие правки без смены поведения, каждая — отдельный коммит,
приложение собирается после каждой.

1. **S1 — `ClipboardImage`**: структура с данными (байты, тип, имя)
   остаётся в Core; `NSImage`-инициализаторы и `fetchImage` уходят в
   `extension ClipboardImage` в UI-файле.
2. **S2 — `ToolResultMeta`**: структура переезжает в отдельный файл
   Core; `ToolResultStore` (SQLite) остаётся в Storage.
3. **S3 — лог**: новый `AppLog.append(_:)` в Core (пишет в
   `MyCoderPaths.logFile`, как сейчас); `MyCoderAPIServer.appendLog`
   становится тонкой обёрткой, 73 вызова переводятся механической
   заменой.
4. **S4 — типы, объявленные «не в той папке»**: `MessageContentSegment`,
   `MarkdownAttributedStringBuilder` (часть без AppKit), `ModelSortOrder`,
   `ModelDropdownItem`, `TitlebarTabsLogic`-типы, `CodeTokenKind`/
   `CodePalette`/`CodeDisplaySettings`, `ProjectCreationMode` — в свои
   файлы на нужном слое. Там, где тип требует AppKit, наоборот, потребитель
   (`MessageStore`, `RenderedPairBuilder`) уходит в UI.
5. **S5 — `AppState` в Services**: 13 файлов, которые его трогают, это
   и есть склейка UI — они идут в слой UI целиком, протоколы не нужны.
   Если позже понадобится сервису событие от UI — через протокол в
   Services, реализованный `AppState`.

Расширения: только 4 типа ядра расширяются в верхних слоях
(`ModelRole`, `MessagePartContent`, `HarnessPromptQuality`,
`CustomProvider`). Это нормально, пока код нижнего слоя не вызывает
методы из этих расширений; если вызывает — метод переезжает вниз.

## 5. Доступ между модулями

Вместо `public` везде — модификатор **`package`** (Swift 5.9, уже
наш `swift-tools-version`): виден всем таргетам пакета, но не
наружу. Меньше шума, не меняет API. `public` только для того, что
реально нужно `MyCoderLint` или внешним инструментам (сейчас ничего).

Порядок на раунд: переносим файлы → компилятор перечисляет
недоступные символы → ставим им `package`. Не помечаем заранее.

## 6. Тесты, линт и проверки по модулям

Таргеты тестов:

| Тест-таргет | Зависит от | Что туда |
|---|---|---|
| `MyCoderCoreTests` | Core | тесты чистой логики (124 файла) |
| `MyCoderStorageTests` | Core, Storage | хранилища, миграции, бэкап (48) |
| `MyCoderServicesTests` | до Services | клиенты, оркестратор, инструменты, рендер, markdown (597) |
| `MyCoderLintTests` | MyCoderLint | правила линтера (1) |
| `myCoderTests` | всё | UI, AppState, харнессы, смоук (192) |

Сделано 2026-12-15. Файл попадал в нижний таргет, если все его символы
объявлены в этом модуле или ниже (скрипт по исходникам, без сборки);
общие помощники тестов, которыми пользуются разные уровни, вынесены в
библиотеки `MyCoderTestSupport` (`RepoRoot`, `SendableBox`) и
`MyCoderStorageTestSupport` (`TestDatabaseScratch`) в
`myCoder/TestSupport`. Если файл не собирается в своём таргете, значит,
он использует символ уровня выше: его место — в таргете выше.

`@testable import` остаётся, но каждого своего модуля.

Команды на модуль:

```bash
swift build --target MyCoderCore
swift test --filter MyCoderCoreTests
```

Скрипт `scripts/test-changed.sh` (новый, раунд 1): по `git diff`
определяет, какие модули задеты, и запускает их тесты плюс тесты всех
модулей выше. Правка в UI — только `myCoderTests`; правка в Core —
всё, но Core-тесты первыми и быстро.

Линт: правила `architecture-models-no-swiftui` и
`architecture-views-no-sqlite` сейчас смотрят на пути
`myCoder/Sources/Models` и `myCoder/Sources/Views`. С новыми папками
их надо переписать на модули: «в `MyCoderCore` нет SwiftUI/AppKit/
SQLite», «в `MyCoderUI` нет SQLite». Тогда линт сам ловит нарушение
границы. Базовую линию `scripts/lint-baseline.json` перегенерировать
после каждого `git mv` (пути меняются, количество — нет).

CI: GitHub Actions на аккаунте сейчас недоступны (лимит оплаты),
поэтому всё запускается локально скриптами. Когда Actions заработают —
одна матрица по модулям с теми же командами.

Аудит: у каждого модуля свой список файлов и свои тесты, поэтому
ревью можно делать по модулю. Чеклист «запущено / прочитано / не
проверено» ведётся отдельно на модуль.

## 7. Раунды переноса (приложение собирается после каждого)

Раунд = один модуль, готовый и проверенный. Внутри раунда — небольшие
коммиты (`git mv` пачками, затем доступ, затем тесты).

**Раунд 0 — швы S1–S5.** Только правки из раздела 4, файлы остаются
на месте. Проверка: `swift build`, полные тесты, lint, `.app`.

**Раунд 1 — MyCoderCore.**
- Папка `myCoder/Modules/Core/Sources` (или `Sources/MyCoderCore`),
  library-таргет, `resources: [.process("Resources")]` переезжает сюда.
- `git mv` ~423 файла; компилятор решает спорные.
- `MyCoderCoreTests` + перенос ~440 тестов.
- Линт-правило «Core без UI/SQLite».
- Проверка `Bundle.module`: ресурсы теперь в бандле `myCoder_MyCoderCore`;
  `build-app.sh` уже копирует все `*.bundle`, но проверить в собранном
  `.app`, что архив промптов и каталог моделей загружаются.

**Раунд 2 — MyCoderStorage.** SQLite-зависимость только у этого модуля.
`MyCoderStorageTests`.

**Раунд 3 — MyCoderServices.** `MyCoderServicesTests`. Отсюда
`Network`.

**Раунд 4 — MyCoderUI и тонкий App.** В executable остаются
`MyCoderApp.swift` (`@main`) и `MyCoderAppDelegate`. В `Sources` нет
файлов вне модулей.

**Фаза 2 (по желанию) — модули-фичи внутри Core/Services.** Сейчас
группы файлов внутри Services ссылаются друг на друга по кругу, поэтому
дробить их раньше нет смысла. Почти независимы уже сейчас:
- `MyCoderLocalization` (9 файлов: `AppLanguage`, `AppLocalization*`,
  `LocalizationRuntime*`);
- `MyCoderToolCalls` (парсеры вызовов инструментов, ~10 файлов);
- `MyCoderCommandSafety` (защита команд, ~10 файлов).
Каждый можно аудировать и тестировать отдельно от всего.

## 8. Риски

- **Ресурсы и `Bundle.module`** в `.app`: в коде уже есть обходы
  поиска бандла; после переноса имя бандла меняется. Проверять
  вживую в раунде 1.
- **Цифры приблизительные**: анализ по именам типов, без компилятора.
  Если файл не собирается в своём слое — он остаётся выше, раунд не
  тащит зависимость вниз.
- **Параллельные правки**: перенос сотен файлов конфликтует с любой
  открытой работой. Раунды делать, когда в `main` нет незакоммиченной
  работы в других ветках/сессиях.
- **Linux-сборка Core** (для проверки здесь): Combine и CryptoKit
  нужны в `#if canImport`. Необязательно; `scripts/logic-harness.sh`
  уже собирает часть чистой логики на Linux.

## 9. Решения владельца

1. Слои как в разделе 3 (Core / Storage / Services / UI) вместо трёх
   (Core / Services / UI) из черновика — Storage отдельно, чтобы SQLite
   был только в одном модуле. Ок?
2. `package` вместо `public`. Ок?
3. Папки: `myCoder/Modules/<Имя>/Sources|Tests` или
   `Sources/<Имя>` (стандарт SwiftPM)?
4. Начинать с раунда 0 (швы) сразу после одобрения?

## Ход

| Дата | Шаг | Статус |
|---|---|---|
| 2026-12-14 | План (этот документ) | ✅ |
| 2026-12-14 | Раунд 0. Швы S1–S5 | ⏳ S1/S2/S3 сделаны (AppLog в Core); S4 частично (ContextQueryPlanner, PromptFragment, SnapshotError, HarnessDecision — по мере extraction); S5 уходит в раунд 4 |
| 2026-12-14 | Раунд 1. MyCoderCore | ⏳ первый транш (71 файл): модуль и `MyCoderCoreTests` отдельно, полный прогон 8006 тестов exit 0; остальные Foundation-файлы переезжают в раундах 2–3 |
| 2026-12-15 | Раунд 2. MyCoderStorage | ✅ первый транш: SQLite-слой (59 файлов с замыканием раунда 3) в `MyCoderStorage`, `MyCoderStorageTests`, ресурсы переехали в Storage (`.module` там же), lint-правило `architecture-storage-no-ui`; сборка, живой запуск и полный прогон 8011 тестов — в проверках раунда 3 |
| 2026-12-15 | Раунд 3. MyCoderServices | ⏳ первый транш: `MyCoderServices` (150 файлов в `Sources/ServicesLayer`): сеть/клиенты, ProjectWebToolExecutor и тулы, оркестратор, ExpectedTask, браузерный движок (AntiBrowser/WebChatDriver), LSP, ротация моделей; замыкание — `DatabaseBridge`/`ToolCall*` в Storage, чистая логика и `ContextPack` — в Core, `MyCoderAPIServer.appendLog` → `AppLog` (шов S3). Проверки: каждый модуль отдельно 0/0, приложение и тесты 0/0, lint 0 новых (3772 ≤ 3773, база перегенерирована под переезды), полный прогон 8011 тестов за 1494 с — одно падение `saveSpecWizardDraft` (флэйк записи в БД под нагрузкой load 17; соло и в предыдущем полном прогоне зелёный), `.app` v2.119.30 собран и запущен (API отвечает, AX-дерево 556 узлов). Не закрыто: остаток `Sources/Services` (342 файла: MyCoderAPIServer, AppActionRouter, AppState-склейка) и `MyCoderServicesTests` — раунд 4 |
| 2026-12-15 | Раунд 4. MyCoderUI + тонкий App | ✅ `MyCoderUI` (258 файлов в `Sources/UILayer`: Views, Theme-остаток, App/AppState, API-мост в `UILayer/Services`), остаток `Sources/Services` (342 файла) распределён: 46 AppState/SwiftUI-связанных — в UI, 296 — в `MyCoderServices` (итого 454); кластер markdown-рендера (builder+cache, MiMoColors, CodeTheme) целиком в Services — типы темы нужны сервисам рендера, параметризация токенов — фаза 2. Тонкий App: executable = только `Sources/AppEntry` (3 файла: `@main`, делегат, реэкспорты); `__myCoderAppState`/`PendingSpecNodePrompt`/`ProjectCreationMode` переехали в UI (`AppGlobals.swift`), `AppEventBus.install(appState:)` — UI-расширением, `ModelSortOrder`/`ModelDropdownItem` — в Core. В `Sources` файлов вне модулей не осталось. Проверки: все модули по отдельности и приложение 0/0, тесты собираются (85 тест-файлов получили `@testable import` своих модулей по §6), lint 0 новых (3728, правила путей обновлены под UILayer), полные прогоны 8011 тестов: 8003 зелёных + 5 исправленных ассертов/фикстур (повторно зелёные соло) и 3 нагрузочных флэйка (CEO-таймаут, perf-порог, кэш подсветки — все соло зелёные), `.app` собран, живой запуск OK (API + AX-дерево, чаты грузятся). Найден и починен прод-баг: `isMyCoderRepository` проверял до-модульный путь MyCoderPaths |

## Ревью коммитов 2026-12-14 (до плана)

Прочитаны диффы 14 коммитов владельца после `d594079`. Исправлено:

- `f517035` — восстановление проекта из бэкапа (`ProjectNamespaceTransfer.replace`)
  создавало заново только основные таблицы: чеклист, снапшоты, индекс
  файлов и граф кода терялись, а кэш «схема создана» оставался, и
  запись падала с «no such table» до перезапуска. То же после удаления
  данных проекта и повторного открытия того же пути. Теперь все
  таблицы пересоздаются, кэши сбрасываются (`ProjectSideTableSchema`).
  Тесты: `replaceKeepsSideTables`, `dropResetsSideSchemaCache`.
- `622d569` — прогрев отрисованных строк для чатов без проекта
  считал хэш с `nil` вместо `""`, поэтому ни одна строка не
  подхватывалась; пункт «Закрепить/Открепить» в меню сайдбара был на
  английском.

Замечания (не правил, вопросы):

- Чеклист чатов без проекта (`session:<id>`) не удаляется при
  удалении чата — таблицы копятся.
- Подгрузка старых страниц (`MessageStore+BackgroundPaging`) тоже
  передаёт `nil` вместо корня проекта — та же потеря кэша для
  старых страниц (было и раньше).
- Кэш переводов в `LocalizationRuntime` растёт без предела, если ключ
  динамический (`L.t(reason)`).

### Чеклист

- Запущено: `git log`/`git diff` коммитов; статический анализ
  зависимостей (Python, по именам типов).
- Прочитано: диффы всех 14 коммитов, код хранилища/бэкапа/пространств
  имён, `Package.swift`, правила линта, `build-app.sh`, черновик
  `2026-12-14-modularization.md`.
- Не проверено: сборка Swift, тесты и линт (здесь нет Swift),
  живое приложение, `scripts/logic-harness.sh` (качает Swift — не
  ставил без спроса), коммиты другой сессии (роутер/ротация).

### На Mac

```bash
swift build 2>&1 | grep -c "warning:"   # ожидается 0
swift test --filter ProjectNamespaceTransferTests
swift test --filter DBOnlyProjectStorage
swift test --filter ProjectTodoStore
swift test --filter ProjectSnapshot
swift test --filter ProjectFileIndex
swift test --filter CodeIndex
swift test --filter RenderedMessageStore
swift test --filter SidebarRightPanelSmokeTests
swift run --disable-sandbox mycoder-lint
./build-app.sh
```

Вживую: правый клик по чату в сайдбаре — «Закрепить» по-русски;
восстановить проект из бэкапа — чеклист и снапшоты на месте.
