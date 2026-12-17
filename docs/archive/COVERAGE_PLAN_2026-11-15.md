# План добивающей покрытия и защита от зацикливания модели

Дата: 2026-11-15. Предыдущий этап: `docs/archive/PLAN_CHECKLIST_2026-11-14.md`.
Цель пользователя: «покрой каждую функцию и цепочку функций тестами полностью,
включая крайние случаи и падающие тесты, пока покрытие не будет более 95%».

## 1. Текущий статус (верифицируемые замеры)

Базовый полный замер (build6): **46.40%** функций (5861/12631), 4645 тестов,
678 сьютов, все зелёные. Разбивка базиса: Services 5200/6992 (74.4%),
Views 245/4742 (5.2%), App 279/686, Models 98/158, Theme 37/51.

Полный замер этой сессии (build7, `llvm-cov export`, 4896 тестов, 703 сьюта):
**63.99%** функций (8083/12631) — прирост **+17.6 п.п.**:

| Область | Было | Стало |
| --- | --- | --- |
| Services | 74.4% | **77.79%** |
| App | 40.7% | **59.18%** |
| Models | 62.0% | **67.09%** |
| Theme | 72.5% | **90.20%** |
| Views | 5.2% | **43.95%** |
| **TOTAL** | **46.40%** | **63.99%** |

Позамерные приросты отдельных файлов (фильтр по файлу, `llvm-cov export`):

| Файл | Было (build6) | Стало | Прирост |
| --- | --- | --- | --- |
| `AppActionRouter+Snapshots.swift` | 2/43 | **41/43 = 95.3%** | +39 |
| `AppActionRouter.swift` | 3/44 | **23/44 = 52.3%** | +20 |
| `AppActionRouter+Projects.swift` | 4/20 | **16/20 = 80.0%** | +12 |
| `MimoServeClient.swift` | 5/44 | **29/44 = 65.9%** | +24 |
| `WebModelDiscovery.swift` | 5/45 | **25/45 = 55.6%** | +20 |
| `DatabaseBridge+MessageParts.swift` | 5/38 | **19/38 = 50.0%** | +14 |
| `MessageAttachmentStore.swift` | 5/12 | **12/12 = 100%** | +7 |
| `PasteRoutingDecision.swift` | 0/2 | **2/2 = 100%** | +2 |
| `ChatPasteCoordinator.swift` | 5/24 | 16/24 = 66.7% | +11 |
| `ChatScrollBridge.swift` | 5/58 | **29/58 = 50.0%** | +24 |
| `InputControls.swift` | 0/125 | **70/125 = 56.0%** | +70 |
| `InputViews.swift` | 0/104 | **55/104 = 52.9%** | +55 |
| `SettingsViews` (6 файлов) | 0 | **296/757 = 39.1%** | +296 |
| `SidebarWorkspaces.swift` | 0/119 | **70/119 = 58.8%** | +70 |
| `WebProvidersSection.swift` | 0/82 | **35/82 = 42.7%** | +35 |
| `WebProviderCard.swift` | 0/64 | **24/64 = 37.5%** | +24 |
| `CenteredInputCard.swift` | 0/45 | **29/45 = 64.4%** | +29 |
| `StorageSettingsView.swift` | 0/98 | **68/98 = 69.4%** | +68 |
| `MessageRowParts` (batch3) | 0 | **4/4 view, все зелёные** | — |

Новые тестовые файлы этой сессии (все зелёные, `.serialized`):

- `myCoder/Tests/AppActionRouterStateTests.swift` — 13 тестов: снапшоты
  (`app.state`, `project.state`, `wizard.state`), безопасные действия `app.*`,
  ветки ошибок параметров.
- `myCoder/Tests/AppActionRouterProjectTests.swift` — 13 тестов: create/open/
  select проекта на временных каталогах, `wizardState` с настоящей
  декомпозицией (узлы, ревизии, связки, next-runnable, linkSession).
- `myCoder/Tests/AppActionRouterSessionActionsTests.swift` — 8 тестов:
  session.new/rename/select/delete/export, chat.send/stop, chat.rollback,
  app.activate, ui.tree/click/setValue-ошибки.
- `myCoder/Tests/AppActionRouterGitTests.swift` — 3 теста: git.refresh/commit/
  push/branch.checkout на настоящем временном репозитории с локальным
  bare-remote (сеть не используется).
- `myCoder/Tests/AppActionRouterGoalScreenshotTests.swift` — 4 теста:
  ui.screenshot без окна, goal.state/list (только чтение), compaction.chooseModel.
- `myCoder/Tests/AppStateStorageMaintenanceTests.swift` — 8 тестов:
  loadStorageStats, projectPathsForMaintenance, архивация/разархивация,
  rename/transcript/delete, vacuumProject, export/import history.
- `myCoder/Tests/MimoServeClientServerTests.swift` — 9 тестов: HTTP-методы и
  все ветки `sendMessage` против изолированного локального python-сервера.
- `myCoder/Tests/WebModelDiscoveryBranchTests.swift` — 13 тестов: fallback'ы
  ChatGPT (pill, текст, login wall, upgrade gate, capability/effort probe,
  параметры модели), discoverAllModels с рекурсией.
- `myCoder/Tests/DatabaseBridgeMessagePartsTests.swift` — 9 тестов: чистый
  разбор всех типов частей (`saveMessagePart` с инъекцией inserter'а) и
  полный цикл записи/чтения (lite/full, hydrateToolResults, tail, olderPage,
  delete).
- `myCoder/Tests/ChatPasteAttachmentTests.swift` — 11 тестов: чистые переходы
  `MessageAttachmentStore`, жизненный цикл `ChatPasteCoordinator`,
  классификация responder'а вставки.
- `myCoder/Tests/ChatScrollBridgeInstanceTests.swift` — 10 тестов: attach/
  detach к настоящему `NSScrollView`, снапшоты геометрии, setOffset, samples,
  hitChain.
- `myCoder/Tests/PlanQuestionLocalProviderExtraTests.swift` — 12 тестов:
  `parseOpenCodeToolPart` (tool/tool-invocation/tool-call), вопросы из
  аргументов, `parseOptions`, жизненный цикл локального провайдера в
  изолированном доме, тексты автоопределения.
- `myCoder/Tests/InputControlsRenderTests.swift` — 14 тестов: меню доступа/
  режима/провайдера/вариантов, поля ввода, тулбар, кнопка отправки, панель
  сборки контекста, выпадающий список рабочих областей.
- `myCoder/Tests/SettingsViewsRenderTests.swift` — 6 тестов: общие настройки
  (все языки), модели/провайдеры, локальные провайдеры, хранилище (+ раздел
  администратора проектов с архивом/сиротами), команды.
- `myCoder/Tests/SidebarWebRoutingRenderTests.swift` — 9 тестов: заголовок и
  сетка рабочих областей, строки действий и секций, веб-секция, карточка
  веб-провайдера, меню маршрутизации.
- `myCoder/Tests/ComponentsBatch2RenderTests.swift` — 4 теста: карточка
  веб-провайдера, центрированная карточка ввода с очередью, пикер модели,
  панель цели.
- `myCoder/Tests/MessageRowPartsBatch3RenderTests.swift` — 4 теста: чипсы
  маршрута, спойлер размышлений, ручка изменения ширины, инспектор тулов.

Побочная стабилизация (не мои тесты, чинены из-за межсьютовой гонки):
`QuotaGateTests` — язык рантайма больше не меняется рендер-тестами настроек;
`MCPHealthSessionTests` — ожидание освобождения общего лимита слотов;
`RenderedMessageStoreTests` — сверка дельты глобальной статистики кэша.

Итог фильтрованного замера роутера (6 файлов): **104/178 = 58.4%**
(было ~20/178).

## 2. Что осталось и почему это не 95% за один проход

- **818 closure/action и ленивых menu/sheet-body в Views**: исполняются только
  по клику; accessibility-дерево собственного процесса пустое
  (`AXUIElementCreateApplication(getpid())` → 1 узел без роли), синтетические
  mouse events до SwiftUI-кнопок не доходят. Окно + `.task` у view с
  git-процессом блокирует main actor — прогон зависает (проверено).
- **`AppAccessibilityBridge` (43 функции)**: `collect/match/walk` исполняются
  только при непустом AX-дереве, которого в тестовом прогоне нет.
- **`goal.*` через `perform`**: `AppActionRouter.homeDirectory` указывает на
  настоящий home → результат зависел бы от целей пользователя; такие тесты
  намеренно не пишутся (вместо них — прямые вызовы `goalRow`).

Путь к >95% — это рендер-партии Views (`NSHostingView` + `.serialized`),
крупные чистые пласты Services и следующая партия юнит-тестов. Полный замер
(8–10 мин) будет выполнен после текущей партии.

## 3. Защита от зацикливания мышления модели (требует утверждения)

Задача: модель в tool-loop'е/интервью может зацикливаться — повторять один и
тот же ответ, один и тот же tool-call, один и тот же вопрос, не приближаясь
к результату. Сейчас защиты точечные (лимит итераций), общей — нет.

Три варианта реализации на выбор (нужно решение владельца):

### Вариант A — Детерминированный loop-guard в харнессе (рекомендуется)

Считать сигнатуры ходов (хеш нормализованных parts/tool-call'ов) в скользящем
окне; при повторе ≥ N раз подряд — мягкий обрыв: обычная ошибка с текстом
«Ответ повторился, уточните задачу», лог причины, без «тихого» упрощения.
Плюсы: чистая функция (`LoopGuard.decide(history:)`), 100% юнит-тестов,
ноль LLM, работает офлайн, объяснимый лог. Минусы: не ловит «смысловое»
зацикливание при разной формулировке.

### Вариант B — Детектор стагнации через бюджет прогресса

Каждый ход получает «очко прогресса» (новый файл, новый tool-результат,
новый вопрос интервью). Если суммарный прогресс за окно ниже порога —
аналогичный мягкий обрыв с отчётом «прогресс отсутствует». Плюсы: ловит
зацикливание при разной формулировке. Минусы: эвристика «что считать
прогрессом» — requires owner-approved правила; сложнее в тестах (нужны fixture'и
истории).

### Вариант C — Внешний судья (judge-model)

После K повторов/окна без прогресса — один дешёвый вызов внутренней модели:
«зациклилось? да/нет». Плюсы: выше точность на смысловом уровне. Минусы:
зависимость от LLM (нельзя покрыть офлайн-тестами полностью), расход токенов,
риспонс латентность; возможен «слепой» совет судьи.

Моя рекомендация: **A сейчас** (чистый, тестируемый, честный), затем —
комбинация **A + порог из B** на уровне tool-loop (число повторов одного
tool-call подряд), и **C** — только как опциональный флаг по запросу.

Что нужно от владельца: выбрать вариант (или комбинацию), порог N и размер
окна, и способ поведения при срабатывании (обрыв с ошибкой / пауза с
уточнением / продолжение с предупреждением).

## 4. Следующие шаги (порядок работ)

Сделано в этой сессии (зелёные замеры — см. §1):

1. ✅ Юнит-тесты `WebModelDiscovery` (fake `BrowserAutomationBridge`),
   `DatabaseBridge+MessageParts` (чистый разбор + запись/чтение),
   `PlanQuestionLogic`, `LocalProviderLogic`, `MessageAttachmentStore`,
   `ChatPasteCoordinator`, `ChatScrollBridge` (экземпляр), `MimoServeClient`
   (локальный HTTP-сервер), `AppState+StorageMaintenance`, `AppActionRouter`
   (6 файлов роутера, git-цепочка на временном репозитории).
2. ✅ Рендер-партии Views (`NSHostingView`, `.serialized`, `pump: 0`):
   `InputControls`, `InputViews`, Settings (6 файлов), `SidebarWorkspaces`,
   `WebProvidersSection`/`WebProviderCard`, `CenteredInputCard`,
   `ModelPickerDropdown`, `MessageRowParts` (batch3).
3. ✅ Полный прогон build7 с замером (4896 тестов, 703 сьюта) — **63.99%**.
4. ✅ Стабилизация межсьютовых гонок (язык рантайма, MCP-лимит, статистика
   кэша отрендеренных пар) и чистка раздутой тестовой БД (325MB → 0; бэкап
   `mycoder-test-global.db.bak-20261115`, разрешение владельца получено).

Остаётся (следующие итерации):

1. Рендер-партии Views: `ChatPanelView`, `RightPanelView`, `GitPanelView`,
   `SidebarChatRows`, `GitPremiumDialogs`, `SpecModelPicker`, `BottomPanelView`,
   `WebProvidersSection` (непустой дом провайдеров), `ModelSettingsProviderColumns`.
2. Services-пласты: `AntiBrowserAutomationBridge` (требует Playwright-стека),
   `LSPClient`, `CodeSyntaxHighlighter`, `WebProviderConfig`, `MessageStore`,
   `AppState.swift`, `AppState+CustomProviders`, `AppState+ModelSelection`.
3. Полный замер после каждой партии; целевая траектория к >95%.
4. После утверждения loop-guard — TDD-цикл: падающий тест → реализация →
   зелёный прогон → подключение в tool-loop.
## 5. Аудит производительности (по запросу владельца, 2026-11-16)

Цель: чаты должны работать асинхронно и без блокировок главного потока;
запросы к разным моделям в чате — тоже асинхронно (параллельно там, где это
осмысленно).

Найденные проблемы (глубина — статический аудит; профилирование Instruments —
отдельный шаг):

1. **Синхронное чтение файлов в `body` SwiftUI-вью** (main thread):
   - `Views/Settings/LSPServersSettingsView.swift` — 5 мест `Data(contentsOf:)`
   - `Views/Settings/MCPServersSettingsView.swift` — 2 места
   - `Views/Components/CenteredInputCard.swift`, `Views/Components/BottomInputBar.swift`
     — загрузка вложений/картинок при рендеринге
   - Фикс: перенос чтения в `.task` + `@State`, кэширование результата.
2. **Блокирующие семафоры внутри async-кода** (съедают кооперативные потоки
   swift-concurrency):
   - `WebQuestionCenter.awaitAnswer(timeoutSeconds: 3600)` → вызывается из
     `InteractiveQuestionRouter.routeIfQuestion` (async), карточка вопроса
   - `WebToolApprovalBox.awaitAnswer` → из `WebChatDriver` (строка 471)
   - Фикс: замена на `AsyncStream`/continuation (асинхронное ожидание без
     блокировки потока).
3. **`DispatchQueue.main.sync`** в `AttachmentImportExecutor` (строки 23, 42)
   — блокирует фоновый поток до главного; при частых вызовах — пробки.
   Фикс: `await MainActor.run`.
4. **Почти нет параллелизма запросов**: `withTaskGroup` — единственное
   использование (`ProviderAutoDetector`). Для одновременных запросов к разным
   моделям — внедрить `TaskGroup` в циклах полных вызовов (после согласования
   семантики).

Уже хорошо (не трогать): `LazyVStack` списка сообщений; кэши рендера
(`RenderedMessageStore`, `MarkdownAttributedStringBuilder.cachedBuild`,
`CodeSyntaxHighlighter.cachedAttributed`); `ContentView` грузит сессии/модели
через `async let`.

План работ (TDD, чистая логика выносится в тестируемые функции):
1. Views-IO: вынести чтение config/вложений из body → `.task`/`@State`, тесты на
   чистые функции чтения/парсинга.
2. Замена блокирующих ожиданий на async-континуации; тесты на таймауты/отмену.
3. `AttachmentImportExecutor` — убрать `main.sync`, тест на deadlock-безопасность.
4. Параллельные запросы к моделям через `TaskGroup` там, где это безопасно;
   тесты на конкурентность (детерминированные фейки).
5. Повторный полный замер покрытия после каждой партии.

---

## Статус на 2026-11-16 (сессия стабилизации)

Закрыто:
- `AppState+WebProviders.swift` — 95.59% регионов / 100% строк (шов
  `refreshWebEffort`, suite `AppStateWebProvidersRefreshTests`, 25 тестов).
- `BrowserProcess.swift` — ~0% → 93.60% R / 97.79% L / 96.77% F
  (suite `BrowserProcessRuntimeTests`, 20 тестов с реальными процессами).
- `FallbackRouter` — suite `FallbackRouterExecutionTests` (15 тестов).

Найдена и устранена причина зависания полного прогона (2026-11-16): код
завершения процессов поллил `Process.isRunning`/`waitUntilExit()` на главном
потоке — под нагрузкой уведомления Foundation не доставлялись, и полный
прогон вис на выходе 71 минуту (EXIT=137). Принцип теперь: ожидание
завершения ТОЛЬКО на уровне ОС (`kill(pid, 0)` + `Thread.sleep`), без
`isRunning`/`terminationStatus`/`waitUntilExit`/`RunLoop.run` на main.

Стабилизация флаков полного прогона:
- `BrowserProcessRuntimeTests`: python-серверы движка переведены на повторный
  bind порта (15с окно), `freePort` проверяет повторным биндом, что порт
  свободен (эфемерный диапазон общий со всеми suites).
- Планируется: окно ожидания задачи в `BackgroundCommandLogicTests` (5с → 30с);
  fail-fast на проигнорированном результате в `E09E10ToolUndoHistoryTests`.

Известные источники дискомфорта полного прогона: suite «Live API Integration»
(120с-таймауты к `http://127.0.0.1:4096`) — требуется решение владельца о
гейте этих тестов в полных прогонах.

---

## Базлайн покрытия (2026-11-17, полная метрика по согласованию)

Метод: 9 чанковых прогонов `swift test --enable-code-coverage --filter`
(буквенные группы suite-тайпов, ~80 suites на чанк — иначе swift-testing
мёртво блокируется на хвосте при ~730 параллельных suites: cooperative-пул
исчерпан блокирующими ожиданиями, процесс виснет на 99% прогона), затем
`llvm-profdata merge` девяти `default.profdata` + экспорт. Все чанки EXIT=0.

**ИТОГО (myCoder/Sources без Views/ и без checkouts/):**
- regions: 18875/24304 = **77.66%**
- functions: 6369/7897 = 80.65%
- lines: 48410/58623 = **82.58%**

Проверка целостности: AppState+WebProviders 95.59% R / 100% L,
BrowserProcess 93.08% R / 98.21% L, OpenCodeServeClient 95.97% R / 98.21% L.

## Очередь целей (по числу регионов к покрытию)

1. `Services/MyCoderAPIServer+Browser.swift` — 137 регионов, 0%
2. `Services/MyCoderAPIServer+WebProviders.swift` — 71, 0%
3. `Services/MyCoderAPIServer.swift` — 99, 10.1%
4. `Services/MyCoderAPIServer+Actions.swift` — 98, 13.3%
5. `Services/WebChatDriver+Overload.swift` — 43, 0%
6. `Services/MyCoderAPIServer+Context/+Scroll/+SendAndWait` — 23/33/24, 0%
7. `Services/ChatScrollBridge+API.swift` — 55, 10.9%
8. `Services/AppAccessibilityBridge.swift` — 122, 11.5%
9. `Services/LSPManager.swift` — 48, 14.6%; `Services/ACPClient.swift` — 60, 16.7%

---

## Обновление 2026-11-17 (вечер): browser API suite

- Новый suite `MyCoderAPIServerBrowserAPITests` (26 тестов, 25.7с, зелёные)
  против ФЕЙКОВОГО движка: python-сервер протокола моста в `Chromium.app`,
  поднимаемом через новый seam `EngineStatusCenter.start(config:)`
  (инъекция конфига — иначе тесты писали бы в реальный профиль).
  Добавлены тестовые хуки `AntiBrowserTabManager.resetConfiguration()` и
  `EngineStatusCenter.resetTabConfigurationForTesting()`.
- Найден и исправлен ПРОДАКШН-БАГ: `AppWindowCapture.frontWindow()` падал
  fatal error на `NSApp` в headless-контексте (тест это обнаружил).
- `MyCoderAPIServer+Browser.swift`: **0% → 81.75% R / 88.89% L**
  (112/137 регионов).
- ИТОГО: regions 19043/24312 = **78.33%**, lines 48927/58642 = **83.43%**
  (было 77.66% / 82.58%). Все затронутые чанки (M, AIB, TEU) перепрогнаны
  с 0 падений.

## Следующая партия (0-процентные API-файлы)

1. `Services/MyCoderAPIServer+WebProviders.swift` — 71 регион
2. `Services/WebChatDriver+Overload.swift` — 43
3. `Services/MyCoderAPIServer+Scroll.swift` — 33
4. `Services/MyCoderAPIServer+Context.swift` — 23
5. `Services/MyCoderAPIServer+SendAndWait.swift` — 24
6. `Services/MyCoderAPIServer+Actions.swift` — 98 (13.27%)
7. `Services/GoalPlanSyncService.swift` — 27
8. `Services/AppConfigurationBackupStore.swift` — 15

---

## Обновление 2026-11-18 (ночь): API-suite'ы #2-#3 + overload

- `MyCoderAPIServer+WebProviders.swift`: 0% → **98.59% R / 99.44% L**
  (suite `MyCoderAPIServerWebProvidersAPITests`, 19 тестов — МЕРЖЕН в
  общий suite браузерного API: `__myCoderAppState` — process-wide глобал,
  и только эти файлы его трогают; общий `.serialized`-suite убирает гонку).
  По пути найдено: имена моделей проходят validator `WebProviderStore.sanitize`
  (load() режет «непохожие» label'ы), кэш store (2с) требует save([]) для
  инвалидации, а на машине разработчика РЕАЛЬНО РАБОТАЕТ AntiBrowser на 5390 —
  тесты изолированы фейковым bootstrap'ом и мёртвым портом (проверено живьём).
- `WebChatDriver+Overload.swift`: 0% → **90.70% R / 99.18% L**
  (suite `WebChatDriverOverloadTests`, 9 тестов за 0.07с — чистый фейк моста
  протокола `BrowserAutomationBridge` со scripted-JS).
- ИТОГО: regions 19161/24312 = **78.81%**, lines 49357/58642 = **84.17%**
  (было 77.66% / 82.58% на старте сессии).

---

## Обновление 2026-11-18 (день): +Scroll и баги, найденные тестами

- `MyCoderAPIServer+Scroll.swift`: 0% → **100% R / 100% L / 100% F**
  (suite — часть мерженного browser-API suite, 14 тестов: GET ?samples=
  incl. крайние случаи 300/abc/multi-param, POST все действия + guards,
  плюс фикстуры с НАСТОЯЩИМ NSScrollView в NSWindow, как в
  ChatScrollBridgeInstanceTests — ok=true пути scrollBy/toTop/toBottom/toAnchor).
- Побочно: `ChatScrollBridge+API.swift`: 10.9% → **67.27% R**.
- **Найдены и ИСПРАВЛЕНЫ три прод-бага тестами:**
  1. `AppWindowCapture.frontWindow()` — fatal на `NSApp` в headless (API
     /api/screenshot ронял процесс). 2026-11-17.
  2. `ChatScrollBridge.hitChain()/windowScrollViews()` — тот же класс
     (API /api/scroll и debugHit роняли процесс в headless).
  3. `MyCoderAPIServer+Scroll.handleScroll` — `return result` вычисляет
     значение ДО выполнения defer: мутации diag в defer НИКОГДА не попадали
     в ответ (waitMs/workMs были мёртвыми полями). Переписано на явный
     finish(_:) на каждой ветви.
- ИТОГО: regions 19230/24312 = **79.10%**, lines 49629/58654 = **84.61%**
  (старт сессии: 77.66% / 82.58%). Все затронутые чанки перепрогнаны
  с 0 падений (S, C, M, W, AIB, TEU).

---

## Обновление 2026-11-18 (вечер): +Context и корень медленности конвейера

- `MyCoderAPIServer+Context.swift`: 0% → **82.61% R / 97.20% L**
  (suite — часть мерженного browser-API suite, 8 тестов: guard'ы app-not-ready,
  message-required (пусто/пробелы/битое тело), полный путь с реальным
  снапшотом `.mimo/file_index.json` через `ProjectFileIndexStore.save`,
  fallback на selectedWorkspace, web-роут (systemPrompt в сводке),
  modelId-оверрайд окна, пустой projectPath). Остаток 4 региона —
  защитные `?? ""` фолбэки (по согласованной метрике lines файл закрыт).
- **ГЛАВНОЕ: корень медленности `ContextPreviewService.run` (~95-143с)
  НАЙДЕН и устранён.** Профилирование фаз показало:
  `ProjectMemoryStore.loadChunks` = 45.9с на пустом проекте, тогда как
  records-load = 46ms, CodeIndexStore.open = 5ms, ensureIndexed = 10ms
  и на свежей изолированной БД весь путь = 22ms. Причина: тестовая
  scratch-БД `mycoder-test-global.db` раздулась до **535 МБ** (каждый
  temp-проект открывал namespace-схему; pool не чистился). Владелец
  разрешил чистку 2026-11-18 (бэкап `.bak-20261118` сделан, оригинал
  удалён). Конвейер в тестах: 94с → **0.34с**. Context-тесты переведены
  на фиксированный temp-путь, чтобы не растить БД заново.
- ИТОГО: regions 19253/24312 = **79.19%**, lines 49735/58654 = **84.79%**
  (старт сессии: 77.66% / 82.58%). Все затронутые чанки перепрогнаны
  с 0 падений (M — 80 suites).

---

## Обновление 2026-11-19: +SendAndWait, прод-баг is_finished, флак языка

- `MyCoderAPIServer+SendAndWait.swift`: 0% → **95.83% R / 99.05% L**
  (suite — часть мерженного browser-API suite, 8 тестов: message-required
  (3 формы), app-not-ready, answered happy path (tail 4 сообщения,
  isFinished/prefix-контракт), незавершённый ответ → timeout, статус-маркер
  "Thinking… (" → timeout, error-ветка (OpenCode Zen error: + оба web-префикса),
  авто-создание standalone-чата без chatId).
- **Найден и ИСПРАВЛЕН четвёртый прод-баг тестами (TDD):**
  `DatabaseManager.insertMessage` хардкодил `messageIsFinished <- true` —
  `Message.isFinished` терялся при сохранении, и streaming-сообщение,
  пересённое посреди ответа, читалось обратно как ЗАВЕРШЁННОЕ (Round 30
  re-save делает это на каждом чанке). Добавлен параметр
  `isFinished: Bool = true`; `DatabaseBridge.saveMessage` передаёт реальное
  `message.isFinished`. `ProjectHistoryExporter` сохранил поведение (default).
- Флак M-чанка устранён: `QuotaGateTests` ассертит текст сообщений квоты
  ("ждем"/"waiting"), а язык интерфейса — process-глобал
  (`LocalizationRuntime.currentLanguage`), который локализационные suite'ы
  переключают без восстановления. Оба теста теперь пинят язык + defer
  restore (2026-11-18, наблюдалось: " esperando " от испанского).
- ИТОГО: regions 19274/24312 = **79.28%**, lines 49841/58655 = **84.97%**
  (старт сессии: 77.66% / 82.58%). Все затронутые чанки перепрогнаны
  с 0 падений (M — 80 suites).

---

## Обновление 2026-11-19 (продолжение): BackupStore + утечка WebProviderStore

- `AppConfigurationBackupStore.swift`: 0% → **86.67% R / 95.45% L**
  (suite `AppConfigurationBackupStoreTests`, 8 тестов за 0.04с: export happy
  path + injected now + недоступное назначение, import happy (settings +
  реестр) + мусор/несуществующий файл + битый registry JSON + битый settings
  JSON). Остаток 2 региона — defensive catch на отказ `replace` в БД
  (без инъекции store не инициировать). Побочно: `AppSettings` получил
  `Equatable` (байт-сравнение JSON ненадёжно — NSDictionary не сортирует).
- **Устранена утечка тестового состояния между прогонками:** мои API-suite'ы
  сидили `WebProviderStore` в `.standard` (в тест-процессе это домен
  `com.mycoder.app.plist` на диске!), и сиды выживали между запусками. Чужие
  suite'ы, читающие `providerOptions` через `rawProviderOptions →
  WebProviderStore.load()` (standard, без инъекции defaults!), видели
  фантомный "web:p1" и падали (`AppStateCustomProvidersTests.renameCustomModel`
  — selection слетал на web:p1). Починка: suite-init API-suite чистит store,
  каждый сидирующий тест — `defer { BrowserAPIHarness.clearProviders() }`.
  Проверено: 169/169 в совместном прогоне, M-чанк 80 suites и A/I/B-чанк
  81 suite — 0 падений.
- **Найдена макро-ловушка Swift-testing:** `@Test("label") {` с `{` на той же
  строке даёт `error: expected declaration` (перенос func на следующую строку
  лечит).
- ИТОГО: regions 19281/24312 = **79.31%**, lines 49847/58655 = **84.98%**

---

## Обновление 2026-11-19 (финал батча): Records + GoalPlanSync

- `DatabaseManagerRecords.swift`: 0% → **100% R / 100% F / 100% L**
  (suite `DatabaseManagerRecordsTests`, 7 тестов: все 8 DTO целиком —
  ProjectRecord, ProjectRegistryRecord, SessionRecord (вкл. поля по
  умолчанию parent/subagent), MessageRecord (учёт токенов/metadata),
  MessagePartRecord, MessagePartRecordLite + все коды DatabaseError).
- `GoalPlanSyncService.swift`: 0% → **100% R / 100% F / 100% L**
  (suite `GoalPlanSyncServiceTests`, 14 тестов: все guard-ветки apply
  (пустой план/нет цели/все done/план не изменился/успех+persist+приоритет
  active над pending), write-fail через read-only `.mycoder`, sync(steps:)
  со статусами, recoveredPlan (свой план приоритетнее, array/dict/неизвестная
  форма/битый JSON/нет файла, projectPath вместо home), healPlanIfNeeded
  (пусто/изменение/без изменений)).
- Побочная проверка: после чистки тестовой БД чанки 7/8 идут **10 секунд**
  вместо 30–87 минут — весь §5-аудит медленности был раздутой scratch-БД.
- ИТОГО: regions 19329/24312 = **79.50%**, lines 49957/58655 = **85.17%**
  (старт сессии: 77.66% / 82.58%).

---

## Обновление 2026-11-19 (ночь): мелкие DTO + звук, сводка сессии

- `ProjectSpecModels.swift`: 0% → **100% R / 100% F / 100% L**
  (suite `ProjectSpecModelsTests`, 10 тестов: все 10 DTO спека полным
  набором полей + Equatable-различение + все кейсы
  `ProjectSpecStoreError` с `errorDescription`).
- `QuestionSoundPlayer.swift`: 0% → **80% R / 92.31% L**
  (suite `QuestionSoundPlayerTests`, 2 теста: анти-спам-окно подавления +
  истечение окна через реальные 2.1с + seam `resetForTesting()`). Остаток
  1 региона — правая ветка `?? NSSound(named: "Pop")`: "Tink" есть в
  /System/Library/Sounds, поэтому fallback недостижим в тестовой среде
  без стаба AppKit (зафиксировано как честный дефект покрытия).
- ИТОГО сессии (2026-11-18/19): regions 77.66% → **79.53%**,
  lines 82.58% → **85.20%**. Закрыто 11 файлов из нулевых:
  +WebProviders, +Overload, +Scroll, +Context, +SendAndWait,
  AppConfigurationBackupStore, DatabaseManagerRecords, GoalPlanSyncService,
  ProjectSpecModels, QuestionSoundPlayer (+4 прод-бага: NSApp×2, diag-defer,
  is_finished). Остаток нулевых: `App/MyCoderApp.swift`,
  `App/MyCoderAppDelegate.swift`, `Models/Task.swift` — GUI-стек и модель
  без исполняемой логики. Следующие цели по весу:
  `MyCoderAPIServer.swift` (99 при 10%), `MyCoderAPIServer+Actions.swift`
  (98 при 14%), `AppAccessibilityBridge.swift` (122 при 11%),
  `LSPManager.swift` (48 при 15%), `ACPClient.swift` (60 при 17%).

---

## Обновление 2026-11-19: HTTP-роутер end-to-end (+ пятый прод-баг)

- `MyCoderAPIServer.swift`: 10.10% → **91.92% R / 97.02% L / 95% F**
  (suite `MyCoderAPIServerHTTPTests`, 11 тестов: `isHeavyRoute` (все ветки),
  end-to-end через РЕАЛЬНЫЙ listener на фиксированном порту — все GET-маршруты
  таблицы, все POST-маршруты (в нашем процессе state == nil → guard-ответы,
  сайд-эффектов нет), 404 для неизвестного пути/метода/мусорной строки,
  Content-Length (нижний регистр + тело + мусорное значение), накопление
  буфера по частям, >4MB → 413, неполный запрос с half-close → EOF без
  ответа, идемпотентный start). Безопасность: `.enabled(if: portIsFree)` —
  если порт 8766 занял реальный myCoder, HTTP-тесты отключены (запросы ушли
  бы в живой сервер); POST'ы — только с guard'ами хендлеров.
  Остаток 8 регионов: `.failed` listener (занятый порт), weak-self nil,
  FileHandle-ветка appendLog.
- **Найден и ИСПРАВЛЕН пятый прод-баг тестами:** `StuckCursorFix` —
  `NSApp` IUO в headless ронял раннер на `GET /api/debug/cursor`
  (CursorDiagnostics.snapshot/topWindowUnderPointer). Guard добавлен
  (пустой снапшот вместо краша) — теперь снапшот честно отвечает в тестах.
- ИТОГО: regions 19453/24313 = **80.01%**, lines 50392/58658 = **85.91%**

---

## Обновление 2026-11-19: +Actions (API действий/select/state/messages)

- `MyCoderAPIServer+Actions.swift`: 14% → **80.61% R / 91.56% L / 86.49% F**
  (suite — часть мерженного browser-API suite, 17 тестов: handleAction
  (session.new успех/неизвестное действие/guard'ы), handleSelect (применение
  выбора + guard'ы), handleState (снапшот + guard), providersInfo
  (web-провайдер + guard), chatsInfo (сессии + guard), messagesInfo
  (с сессией/без/guard), resolveSendTargets (все ветки: chatId→materialize,
  workspace→project-сессия, standalone, echo = фактическое состояние —
  неизвестная модель честно режется в ""), handleSend (guard'ы + happy
  path «sent»), jsonResponse/notFound форма).
- ИТОГО: regions 19484/24313 = **80.14%**, lines 50581/58658 = **86.23%**
  (функции 83.04%). M-чанк: 82 suites, 0 падений.

---

## Обновление 2026-11-19 (утро): 6 файлов + седьмой прод-баг

- `AppAccessibilityBridge.swift`: 11% → 12.2% (тесты — только guard-слои:
  headless-активация + честные ошибки разрешения; дерево AX private и
  требует GUI — зафиксированный честный предел). Попутно исправлен
  СЕДЬМОЙ прод-баг: `activate()` звал `NSApp.activate` на IUO (nil в
  headless) — ронял раннер при любом AX-вызове.
- `AppState+Goal.swift`: 2.78% → **86.11% R / 94.44% L / 84.62% F**
  (11 тестов: projectUndoManager, currentSessionGoal, goalContext (все
  фолбэки), undoLastAction (нет сессии/нет workspace/пустой стек/сломанная
  запись → failed), publishShellActionNotice с реальной авто-очисткой 2.5с,
  setCurrentSessionGoal (нормализация + persist + no-op)).
- `ScreenshotsStore.swift`: 17.39% → **85.71% R / 95.88% L**
  (6 тестов + фейковое окно: captureAndSave happy/fail, list (фильтр PNG,
  сортировка, resourceValues), reveal, directory, ShotInfo.dictionary).
  Попутно — СЕДЬМОЙ прод-баг: captureAndSave возвращал неразрешённый путь
  (/var/...), а list — разрешённый (/private/var/...): один файл двумя
  строками. Добавлен `canonicalPath` (та же механика, что у list).
- `DatabaseBridge+Navigator.swift`: 17.39% → **73.91% R / 94.12% L**
  (9 тестов: navigator index, count-before, message window (все края +
  clamp'ы + nil), older/newer pages (все края), MessageWindow-свойства).
- `SubagentRunner.swift`: 17.14% → **100% R / 100% F / 100% L**
  (7 тестов: title/isReadOnly/roleName + launch с unsupported/dead-endpoint
  И полный tool-loop против НАСТОЯЩЕГО фейкового OpenAI-сервера (NWListener,
  scripted-ответы) — read-only вызов исполняется, мутация → «denied»).
- `ProjectDatabaseRecords.swift`: 12.5% → **100% R / F / L** (6 тестов DTO).
- `InteractiveQuestionRouter.swift`: 9.09% → **72.73% R / 89.66% L**
  (4 теста: formatResult + routeIfQuestion: не-вопрос/невалидные аргументы/
  полный round-trip через WebQuestionCenter.resolve).
- `Models/Task.swift`: 0% → **100% R / F / L** (5 тестов: TaskStatus Codable,
  TaskItem дефолты, Goal init/progress/computed).
- `ContextAssemblyLogState.swift`: 13.33% → **93.33% R / 97.67% L**
  (4 теста: guard'ы пустого sessionID, полная цепочка begin→start→finish→
  finalize (фиксировано: finalize честно досаживает записи пропущенных
  стадий), ленивый start, finish неизвестного действия = 0 записей).
- ИТОГО: regions 19659/24319 = **80.84%**, lines 51127/58673 = **87.14%**
  (функции 83.70%). Старт сессии: 77.66% / 82.58%. Все затронутые чанки
  перепрогнаны с 0 падений (0, 1, 3, 5, 6, 8 — 106/83/82/84/79/73 suites).

---

## Обновление 2026-11-19 (день): LSPManager против настоящего SourceKit

- `LSPManager.swift`: 14.58% → **83.33% R / 87.88% L / 90% F**
  (suite `LSPManagerTests`, 10 тестов с ИЗОЛИРОВАННЫМ home: пустой реестр
  (nil/summary nil/perform error), НАСТОЯЩИЙ `/usr/bin/sourcekit-lsp`
  (start + hover + definition + references + completion + diagnostics с
  ОТНОСИТЕЛЬНЫМ путём), команда не в PATH (failure запоминается),
  бинарник без LSP (`true` → throw → catch → failure → resetFailures
  ретраит), неизвестное расширение (nil), unknown operation,
  «no definitions found» (позиция вне файла — честный пустой результат),
  echo-сервер (cat → протокол ломается → error-строка)).
  Весь LSP-REAL: фейков только PATH и файлы — протокол живой.
- ИТОГО: regions 19680/24319 = **80.92%**, lines 51168/58673 = **87.21%**
  (функции 83.74%). Старт сессии: 77.66% / 82.58% regions/lines.
  Все затронутые чанки перепрогнаны с 0 падений (0, 1, 3, 5, 6, 8).
- Очерёдность дальше (по регионам): ACPClient (60 @ 17%),
  AppState+Serve (38 @ 24%), WebChatSurfaceLogic (19 @ 26%),
  AppState+FileIndex (34 @ 29%), MimoServeConnectionManager (42 @ 31%),
  AppState+Projects (48 @ 31%), MiMoCopy (48 @ 33%), FileDropLogic (67 @ 37%),
  AppAccessibilityBridge (123 — GUI-предел, только guard-слои).

---

## Обновление 2026-11-19 (вечер): ACP-транспорт + Serve + жалоба stub

- `ACPClient.swift`: 16.67% → **76.12% R / 91.30% L** (в merged — выше за
  счёт DTO-suite `ACPClientTests`). Suite `ACPTransportTests` (10 тестов):
  send happy/500→httpError/Bearer, stream (content/reasoning/toolCalls/
  finish/[DONE]/битый-JSON/500), health happy+404, listModels
  (data/models-fallback/пусто/500), init?(битый URL). Фейковый ACP-сервер
  на NWListener.
- **Найден и ИСПРАВЛЕН восьмой прод-баг тестами:** SSE-парсер
  `streamChatCompletion` ждал blank line между SSE-кадрами, но
  `URLSession.AsyncBytes.lines` пустые строки НЕ отдаёт (и \n, и \r\n) —
  content/reasoning/finish события были мёртвыми (в потоке возможно было
  только .done). Парсер теперь флашит кадр на следующей data-строке,
  на пустой строке и на [DONE]/конце потока.
- `AppState+Serve.swift`: 23.68% → **89.47% R / 96.83% L / 90.91% F**
  (suite `AppStateServeTests`, 9 тестов: loadCustomProviders (пусто/битый
  URL/дедуп/disabled), connectToServe (healthy/unhealthy/недостижимый —
  фейковый MiMoServe на NWListener), stopServe (фолбэк/очистка выбора)).
- **Найден и ИСПРАВЛЕН девятый прод-баг (молчаливый стаб):**
  `ProviderDuplicationLogic.removingDuplicates` после коммита round-6
  «Remove Auto Free» осталась `return providers` — no-op; ветка
  дедупликации в `loadCustomProviders` была мертва. Реализация
  восстановлена (свёртка по id, выживает первая строка) + 3 новых теста
  в `ProviderManagementTests`.
- ИТОГО: regions 19776/24327 = **81.29%**, lines 51452/58714 = **87.63%**
  (функции 84.05%). Старт сессии: 77.66% / 82.58%. Чанки 5 (86 suites) и
  2 (77 suites) — 0 падений.

---

## Обновление 2026-11-19 (ночь): стабилизация таймаутов под нагрузкой чанка

- Чанки 3/5 падали в прогоне chunk27 (12+4 issue): НЕ логические баги,
  а таймаут-флаки под нагрузкой, когда 83-88 suites параллельно поднимают
  python-серверы и браузерные движки:
  - `MimoServeClientServerTests`: окно анонса порта 2с → 20с;
  - `MyCoderAPIServerHTTPTests`: read 5с → 30с, write/ready 2с → 10с;
  - `InteractiveQuestionRouterTests`: окно регистрации 5с → 15с;
  - `AppStateGoalTests`: авто-очистка notice 3.5с → 6с;
  - `BrowserProcessRuntimeTests`: подтверждён как чистый флак — изолированно
    20/20 за 27с, в чанке падал (.exitedEarly / pidFile) из-за деградации
    планировщика под загрузкой.
- Перезапуск chunk28: **chunk3 = 83 suites / 0 падений, chunk5 = 88 suites /
  0 падений** — оба profdata сохранены.
- ИТОГО: regions 19879/24327 = **81.72%**, lines 51665/58714 = **87.99%**
  (функции 84.36%).

---

## Обновление 2026-11-20: FileDrop/GoalsHelpers/SearchPalette/MessageQueue

- `FileDropLogic.swift`: 37.31% → **82.09% R / 90.95% L / 83.33% F**
  (suite `FileDropLogicTests`, 14 тестов: fileURLs (legacy NSFileNamesPboardType,
  fileURL-строка, readObjects NSURL, дедупликация, https → guard isFileURL),
  canAccept/parse (файлы/PNG/TIFF/NSImage-fallback/пусто), applyDrop в
  MessageAttachmentStore и в Binding-форму — через РЕАЛЬНЫЕ NSItemProvider
  (fileURL/item-as-Data/String/nil-ветки), guard'ы пустых provider'ов).
- `AppActionRouter+Goals.swift`: 41.46% → **79.55% R / 84.21% F / 77.21% L**
  (suite `AppActionRouterGoalHelpersTests`, 11 тестов: goalContext (параметры
  chatID/projectPath + пустые строки + наследование от сессии), goalRow (все
  поля + NSNull), goalState (видимые цели + activeGoalId), applyGoal
  (create с пустым/непустым заголовком, list, start/pause/resume/edit/delete,
  scope по параметрам), screenshot (path/без пути → headless captureFailed),
  verifyGoal (нет активной цели → notFound)).
  ПОБОЧНО: `AppActionRouter.homeDirectory` получил тест-seam
  (`TestRunDetector.isRunningTests` → temp-home, паттерн
  `AppState.registryHomeDirectory`) — иначе goal.* писали бы в реальный
  `~/.mycoder/goals.json` пользователя.
- `SearchPaletteLogic.swift`: 40.74% → **88.89% R / 91.46% L**
  (suite `SearchPaletteLogicTests`, 9 тестов против РЕАЛЬНОЙ FTS5 в тестовой
  БД: пустой запрос, title-fallback, FTS-ранжирование в пуле, хит ВНЕ пула
  → fallback (аудит 2026-09-08), searchWithinSession hit/miss/спецсимволы/
  апостроф в sessionId (sqlEscape)). Сиды с UUID-маркерами — не пересекаются
  с чужими данными.
- `MessageQueue.swift`: 42.86% → **95.24% R / 97.73% L / 93.33% F**
  (suite `MessageQueueTests`, 9 тестов: enqueue (поля, FIFO, sessionID чужого
  чата), processNext (FIFO/без хендлера/пусто/на паузе), pause/resume,
  remove byID (есть/нет), cancelPending(at) границы, cancelAll, isEmpty).
- ИТОГО: regions 19971/24330 = **82.08%**, lines 51912/58720 = **88.41%**
  (функции 84.72%). Старт сессии: 77.66% / 82.58%. Затронутые чанки
  перепрогнаны с 0 падений (0, 3, 4, 5 — 106/83/84/89 suites).

---

## Обновление 2026-11-21: адаптеры отката, web_search, сервер, проекты

- `RollbackSwiftAdapters.swift`: 36.67% → **93.33% R / 98.59% L / 90% F**
  (suite `RollbackSwiftAdaptersTests`, 13 тестов: restorer (проектная ветка —
  реальное восстановление файла из снапшота; глобальный фолбэк при
  неинициализируемом projectPath и nil), trashStore (копия с UUID-именем +
  несуществующий → nil), undoMarker (проектная can_undo + глобальный UPDATE
  с экранированием кавычки), loader (реальная undo-запись через
  executeWithUndo → ref со всеми полями incl. messageID; фолбэк;
  ref(from:) nil-path; ref(globalRow:) — строки через JSONSerialization:
  литеральный словарь с Int НЕ приводится к Double, а парсинг JSON даёт
  NSNumber с бриджем — зафиксировано тестом дефолтов)).
- `ProjectWebToolExecutor+WebSearch.swift`: 40.74% → **96.30% R / 97.83% L / 100% F**
  (suite `ProjectWebToolExecutorWebSearchTests`, 11 тестов: пустой запрос;
  инъекция `webSearchFetch` (рендер / no-results / responseTooLarge /
  rateLimited / generic); реальный `fetchSearchHTML` через URLSession +
  `FakeFetchProtocol` (URLProtocol на хосте выдачи): 200 → UA/Accept + парсинг,
  429, 500, невалидный UTF-8, 1 000 001 байт — БЕЗ обращения к DuckDuckGo).
- `ChatPasteCoordinator.swift`: ПРОД-БАГ ИСПРАВЛЕН — `performPaste`/`handleKeyDown`/
  `handlePasteAction` разворачивали IUO `NSApp` (в headless — фатальный краш
  процесса; в приложении — потенциальный краш до готовности NSApp). Теперь
  `NSApp?.keyWindow` / `NSApp?.sendAction(...) ?? false` (10-й баг этой сессии,
  найден тестом). Покрытие: 40% → **41.38% R / 64% F** (suite
  `ChatPasteCoordinatorTests`, 3 теста: start-идемпотентность, register/unregister
  (guard `===`), performPaste headless → false). Приватный `handleKeyDown`
  недостижим: локальный NSEvent-монитор не вызывается через `NSApp.sendEvent` —
  честный GUI-предел.
- `AppState+Projects.swift`: 54.17% → **83.33% R / 93.46% L / 88.89% F**
  (suite расширен до 15 тестов: `startSpecNodeCoding` happy (реальный spec-store:
  ревизия + узел → чат создан, статус running, связь node-session, prompt в
  `pendingSpecNodePrompt`, мастер закрыт), не-runnable узел → сессия удалена,
  `openSpecNodeChat` happy (Chat из project DB), ghost-link → materialize nil;
  заметка finishWizard при незавершённом чеклисте — задокументированный
  контракт, код её игнорирует).
- `AppState+Server.swift`: 31% → **96.77% R / 99.15% L / 91.67% F**
  (suite `AppStateServerConnectionTests` — отдельный `.serialized`-suite в
  файле `AppStateServerTests.swift`, 10 тестов против фейкового MiMo-сервера на
  NWListener: opt-in флаг; миграция «Plan mode» + mimo-auto; connectToServer
  (выключено / healthy + syncAccessLevel → .editAutomatically / unhealthy);
  loadSessionsFromServer (мердж серверных + сохранение standalone; менеджера
  нет → только БД); loadModelsFromServer (healthy → каталог в defaults;
  сервер лежит → catch-ветка)).
- Побочные фиксы сессии: `Project.init` — один захват `Date()`
  (`lastOpenedAt == createdAt` инвариант; флейк `ProjectModelTests` при двух
  тиках); `AppConfigurationBackupStore.export` — seam `registry:` (сравнение
  bundle с ЖИВЫМ реестром было гонкой при параллельных suite'ах);
  `AppStateGoalTests.noticeAutoClears` — поллинг вместо фиксированного sleep
  (публикация notice под нагрузкой чанка приходила на 4-й секунде).
- Метрика (полный мерж после чанков 0,1,2,3,4,5,7,8 — все зелёные):
  **regions 82.11%, lines 88.22%, functions 84.83%**.
  ВАЖНО: в прогоне чанка 3 (02:51) все 10 HTTP-тестов роутера были SKIPPED —
  пользовательское приложение держало порт 8766; покрытие роутера
  (`MyCoderAPIServer` 91% → 11%) восстановится перепрогоном чанка 3,
  когда приложение закрыто (фоновый job ожидает освобождения порта).

---

## Обновление 2026-11-21 (вечер): reranker, AppState+Database, восстановление HTTP

- `RerankerService.swift`: 42.86% → цель — suite `RerankTransportTests`
  (8 тестов: URLSessionRerankTransport через URLProtocol-перехват — happy
  POST /rerank, unreachable, 500, не-JSON, count mismatch; LlamaCppReranker —
  guard ≤1 чанка без транспорта, fail-strict входной порядок, count mismatch
  → fail-open). Существующий `MemoryRerankTests` покрывал fail-open/server-order
  против заглушек — здесь именно URL-слой.
- `AppState+Database.swift`: 41.07% → **83.93% R / 96.37% L / 85.71% F**
  (suite `AppStateDatabaseTests`, 14 тестов: createOrUpdateProject +
  loadProjectsFromDatabase (gitBranch → workspace), toggleProjectPin,
  loadSessionsFromDatabase (standalone-ключ / неизвестный id → fallback /
  мердж с сохранением standalone + tasks / устаревшая селекция → guard),
  createSessionInDatabase (резолв / отказ), archiveSessionInDatabase, ключи
  провайдеров через системное хранилище ключей (save/get/delete + getSecureAPIKey хранилище ключей-ветка
  и plain-фолбэк, cleanup по паттерну SendRoutingTests), searchMessagesInDatabase
  (FTS-хит: db.searchMessages отдаёт id СООБЩЕНИЙ), loadUsageDataPoints,
  initializeDatabase полный цикл, StorageStats-форматтеры).
  ПОБОЧНО: обновлённый suite `AppStateServerConnectionTests` — connectToServer
  healthy применяет permission edit=allow/bash=ask → .editAutomatically.
- Ловушка тула (на будущее): python-запись файла через heredoc оставляла
  литеральные `\\(UUID()...)` в Swift-строках — все temp-директории получали
  ОДНО имя → UNIQUE constraint на projects.path. Проверка: `grep -c '\\\\(' file`.
- Порт 8766: в прогоне чанка 3 (02:51) все 10 HTTP-тестов были SKIPPED —
  пользовательское приложение держало порт; после его закрытия фоновый job
  перепрогнал чанк 3 (07:07, 83 suites, **HTTP skipped: 0**) — покрытие роутера
  `MyCoderAPIServer` восстановлено в мерже.

---

## Обновление 2026-11-21 (ночь): EngineLocator / Connectivity / MessagePartsBuilder

- `EngineLocator.swift`: 50% → **93.75% R / 97.67% L / 100% F**
  (suite `EngineLocatorTests`, 7 тестов: verify — рабочий бандл (исполняемый
  бинарь + Info.plist → версия + isVerified), неисполняемый → nil, без
  Info.plist → пустая версия, несуществующий путь → nil; locate — `engine.path`
  из UserDefaults ведёт к движку, битый путь не возвращается; описание ошибки).
- `AppState+Connectivity.swift`: 50% → **100% R / 100% L / 100% F**
  (suite `AppStateConnectivityTests`, 8 тестов: remembered-состояние, серверные
  провайдеры (+гашение через ProviderEnablementStore), кастомные (enabled +
  требования API-ключа), web-провайдеры (web:<id> + loginConfirmedAt),
  локальные (LocalProviderLogic.load() читает UserDefaults.standard — сид с
  cleanup по паттерну SendRoutingTests), кэш TTL + invalidate).
- `MessagePartsBuilder.swift`: 46.77% → **98.39% R / 98.94% L / 90.91% F**
  (12 тестов в существующем suite `MessagePartsBuilderTests` в файле
  `MessageSendOptionsTests.swift` — добор краёв: build с невалидными вложениями,
  imagePart с пустым base64 → nil, filePart без пути → nil, base64FromDataURL
  края (не-data:, нет запятой, нет ;base64, пустой payload; фактическое
  поведение пустого mime: split отбрасывает пустые подпоследовательности →
  "base64", фолбэк octet-stream недостижим — зафиксировано), isImageMimeType,
  mimeType(for:) все FileType + unknown по расширению, displayParts с фильтром).
  Ловушка ожиданий: `.dart` → "application/dart" (не text/dart).
- Метрика перед этим батчем (чанки 0-8 зелёные): regions **82.69%**,
  functions **85.30%**, lines **89.16%**.

---

## Обновление 2026-11-21 (утро): системное хранилище ключейManager / MimoServeModels / regex-фикс

- `системное хранилище ключейManager.swift`: 50% → **94.12% R / 97.26% L / 100% F**
  (suite `системное хранилище ключейManagerTests`, 7 тестов: save/get/delete/hasAPIKey roundtrip
  + notFound (do/catch — системное хранилище ключейError не Equatable), migrateAPIKeysFromPlainStorage,
  getAllProviderIDs (только api_key_*), deprecated secret_*/encrypted_*
  roundtrip'ы, описания ошибок). UserDefaults.standard — все ключи с
  UUID-тегом и cleanup в defer.
- `MimoServeModels.swift`: 49.70% → **71.01% R / 68.08% L** (в изоляции;
  в мерже выше)
  (suite `MimoServeModelsTests` расширен до 18 тестов: fileContent/fileStatus,
  VCS diff (keyed/bare/file-алиас/дефолты/round-trip), sessionCreate,
  message response — все ~10 видов MimoMessagePart incl. tool с state-объектом
  (OpenCode-форма: input-объект → JSON, output-объект → JSON, pending → nil),
  file+data image, неизвестный тип → other, textContent, tool-call фолбэк-ключи
  (name/arguments/id), SyncStart* (session/id/пустая формы + encode),
  config + permission).
  ПОБОЧНО: `MimoMessagePart` получил синтезируемый `Equatable` (тесты
  сравнивают части). НАХОДКА: `MimoMessagePart.encodeToolInput` + приватные
  `ToolPartInput/Question/Option` НИКЕМ не вызываются — мёртвый код
  (~25 строк), кандидат на удаление (отдельная задача, не трогаем молча).
- ИНФРА-ФИКС: regex чанков (S/C/P/MQ/WF/AIB/TEU/RGNH/LDOV) не покрывал буквы
  K и Z — `системное хранилище ключейManagerTests` и `ZCodeFeatureTests` НИКОГДА не запускались
  в чанковых прогонах. Добавлены K|Z в bucket-чанк 8 (74 → 80 suites, 549
  тестов).
- Метрика (полный мерж, все чанки зелёные): regions **82.90%** (20172/24332),
  functions **85.44%** (6755/7906), lines **89.26%** (52421/58730).

---

## Директива владельца (2026-11-22): системный промпт для всех моделей

Дописать в системный промпт **для всех моделей** (включая внутренние и
внешние провайдеры) следующее требование:

> Если какая-то тема непонятна или не изучена — проводить глубокое изучение
> темы до 5 вложенных ссылок и сохранять результаты в отдельные файлы в папке
> проекта `investigation/` (или `исследования/`). Для всех библиотек и задач,
> с которыми придётся работать, **в первую очередь использовать официальную
> документацию**: сначала полностью изучить тематику вопроса и зафиксировать
> правильные действия в файлах, а не «отфонаря тыкаться» методом проб и ошибок.

Цель: модель не должна действовать вслепую — сначала изучает тему по
официальным источникам и первоисточникам (до 5 уровней ссылок), кладёт выводы
в `investigation/`, и только потом пишет код/делает изменения.

---

## Директива владельца (2026-11-22): адвокат дьявола вместо точечного контекста

**Вместо точечного контекста ввести взаимозаменяющийся переключатель.**
Внутренняя модель работает как «адвокат дьявола»: анализирует проект и
ответы большой внешней модели, сопоставляя их с изначальной задачей и
текущими результатами. Каждый раз жёстко критикует и тычет носом, что именно
сделано не так, и даёт советы, что нужно изучить и какие планы построить для
правильного выполнения. Роль — как учитель на самостоятельной домашней работе
с учеником: направляет, но не подсказывает готовое решение.

**Компактизация при достижении/переполнении заданного контекста.** При
переполнении текущего контекста делать сжатие и суммаризацию:
- все главные мысли, основную цепочку событий;
- какие пункты плана выполнены, а какие ещё нет;
- главные мысли и решения;
- какие из решений были отменены;
- то есть сжато всю хронологию и основные тезисы — развёрнуто и дотошно,
  **без ограничения по токенам**;
- главное — чтобы всё было учтено, без воды и лишних размышлений.

---

## Директива владельца (2026-11-22): глубокий поиск решения при затруднении

Добавить в системный промпт для **всех моделей** (английский, вежливая,
но настойчивая формулировка вместо грубого оригинала):

> **When you cannot solve a problem, keep searching — do not give up and do
> not guess.** Search the web thoroughly: follow at least 3 levels of nested
> links, and if no answer is found, deepen to 5 levels. The solution may be
> discussed on a forum, Stack Overflow, Reddit, a vendor's issue tracker, or
> GitHub Issues — check those sources explicitly. Cover the widest possible
> range of search results, and inspect specialized resources for the topic.
> Treat this as a deep research task: read multiple independent sources,
> cross-check them, and only then act. Record what you learned (sources,
> candidate fixes, why one was chosen) before applying a change.
