# Аудит настроек индексации и оркестратора (со скриншота владельца)

Дата: 2026-12-14. Метод: чтение кода по факту (файл:строка), без изменения
поведения. Каждое утверждение ниже — с местом в коде. Что требует живой
проверки на приложении — помечено отдельно.

## 1. «Обновлять кодграф автоматически» — `settings.indexNewFolders` (по умолчанию вкл)

- Флаг: `Settings.swift:37`, дефолт `true` (`Settings.swift:65`), UI-биндинг
  `IndexingSettingsView.swift:8-13`.
- Что делает: после FSEvents-переиндексации изменённых файлов
  (`AppState+FileIndex.swift:44` baseline и `:66` инкремент) при включённом
  флаге вызывает `CodeGraphAutoUpdater.shared.schedule(projectPath:)`.
- «Через пару секунд»: debounce в `CodeGraphAutoUpdater.swift:23,32` —
  `schedule` отменяет предыдущий pending-item проекта и ставит
  `DispatchWorkItem` через `delay` (константа `debounce` того же файла);
  затем `updateGraph` → `CodeIndexService.ensureIndexed`.
- Зависимость: работает только при включённом `indexRepositories` —
  вотчер не стартует без него (`AppState+FileIndex.swift:14` guard).
- Выключен: индекс файлов обновляется как раньше, граф не перечитывается
  (устаревает до следующего ручного/поискового вызова ensureIndexed).
- Хранение после п.4 плана: граф — таблицы `<prefix>_code_*` в основной БД.

## 2. «Индексировать репозитории для мгновенного grep» — `settings.indexRepositories` (по умолчанию вкл)

- Флаг: `Settings.swift:38`, дефолт `true`; UI `IndexingSettingsView.swift:15-20`.
- Что делает: `updateProjectFileIndexWatcher` (`AppState+FileIndex.swift:7-14`)
  запускает FSEvents-watch и фоновый baseline-скан очереди
  `projectIndexUpdateQueue`; инкремент — `ProjectFileIndexEventUpdater`.
- Потребители: `searchProjectFiles` (`AppState+FileIndex.swift:93`) и
  `@`-пикер (`inputDropdownContext`, fileNames из индекса). Поиск читает
  индекс, не сканирует диск синхронно.
- Выключен: вотчер останавливается, `searchProjectFiles` возвращает `[]`,
  fileNames пусты (`AppState+FileIndex.swift:97,116`) — честно, без
  устаревшего индекса.
- Цена baseline: капы в `ProjectFileIndexLogic` — до 30 000 записей,
  суммарный скан до 400 МБ (`defaultMaxIndexRecords`,
  `defaultMaxScanBytes`), текст для поиска усекается до 96 КБ/файл.
- Хранение после п.4: строки `<prefix>_file_index` в основной БД,
  searchableText сжат zlib; гигантского JSON больше нет.

## 3. Режимы контекста: Обычный / Точечный / Оркестратор

- Модель режимов: `ContextMode.swift` (`.normal`, `.pointContext`,
  `.orchestrator`), UI — три тумблера в `AgentSettingsView.swift`
  (`binding(for:)`): включённая строка = активный режим, выключение
  точечного/оркестратора возвращает `.normal`.
- **Обычный**: контекст не собирается, сообщение уходит как есть; остаётся
  только автосжатие при переполнении окна модели.
- **Точечный**: перед отправкой `PointContextIndexLogic.records`
  гарантирует индекс (пуст → один скан и сохранение), из индекса
  собираются точные файлы/символы/строки как доказательства; текст
  сообщения не меняется.
- **Оркестратор**: точечный контекст + внутренняя модель ведёт ход:
  ставит цель из задачи и после каждого ответа разбирает работу как
  «адвокат дьявола» (`ChatPanelView+QualityGate.swift:58-63`):
  `AnswerQualityGateRunner.evaluate` запускается после КАЖДОГО
  завершённого хода, даже без плана в проекте; при необходимости —
  авто-продолжения до `AnswerQualityGate.maxAutoContinues`.
- Доступность: без внутренней модели (`InternalModelStore.shared`)
  точечный и оркестратор недоступны — `selectContextMode` отклоняет
  запись, в настройках баннер внутренней модели
  (`AgentSettingsView.swift:11`).

## 4. Внутренняя модель и цена оркестратора

- Хранилище назначений: `InternalModelStore.swift` (ключ
  `com.mycoder.internalModels`), `shared`.
- Лишние вызовы на ход в оркестраторе (минимум, по коду):
  1. постановка цели/плана при intake (`OrchestratorGoalLogic.swift:28,62`);
  2. разбор «адвоката» после каждого завершённого ответа внешней модели
     (`ChatPanelView+QualityGate.swift`, `GoalCompletionAssessor`);
  3. оценка готовности пунктов при закрытии плана.
- Честные пропуски: гейт пропускает ход, если модель недоступна, вердикт
  не парсится, план завершён или ход не настоящий ответ (Error/стоп) —
  `ChatPanelView+QualityGate.swift:11-14` и guard-ы в
  `runAnswerQualityGate`. «Не подсказывает решения» — формулировка
  вердикта из `GoalPromptView.swift` (devil's-advocate verification prompt).
- Живая проверка нужна: фактическое число вызовов внутренней модели и их
  длительность на обычной отправке (логи/замеры в приложении не смотрел).

## 5. «Параллельных субагентов» и «Ожидаемых задач на чат»

- Настройки: `expectedTaskMaxParallel`, `expectedTaskMaxPerChat`
  (`Settings.swift:42-43`, хранимые optional, UI `AgentSettingsView.swift:22-50,125-134`).
- Разрешение: `ExpectedTaskLimits.resolved`
  (`ExpectedTaskIntakeLogic.swift:24-38`): дефолты parallel=3, perChat=8;
  клампы parallel 1…5, perChat 1…50.
- Смысл: потолки диспетчера ожидаемых задач (`ExpectedTaskDispatcher`):
  сколько воркеров параллельно и сколько задач суммарно на один чат.

## 6. «Проверять результаты перед коммитом» — `expectedTaskVerifyRequired`

- Настройка: `Settings.swift:44`, дефолт через `ExpectedTaskLimits`
  `verifyRequired=true` (`ExpectedTaskIntakeLogic.swift:24`); UI-биндинг
  `AgentSettingsView.swift:36-41,136-139`.
- Что делает: задача/воркер несёт `verifyRequired`
  (`ExpectedTask.swift:73`); диспетчер (`ExpectedTaskDispatcher.swift:183`)
  при `task.verifyRequired && limits.verifyRequired` не пропускает этап
  верификации результата перед признанием задачи выполненной. Выключено —
  этап проверки пропускается.
- Точная механика «коммита» (merge worktree-результатов) — в
  `ChatPanelView+ExpectedTasks.swift` (worktree-путь запуска воркера,
  `runWorktreeWorker`); живой прогон не гонял.

## 7. «Изолированные worktree для параллельных воркеров»

- Настройка: `workerWorktreesEnabled` (`Settings.swift:47`), дефолт —
  выкл (`WorktreeWorkerSettingsLogic.defaultEnabled=false`,
  nil = off); UI `AgentSettingsView.swift:43-48,141-145`.
- Что делает: `canLaunch(enabled:maxParallel:runningWorkers:)`
  (`WorktreeWorkerSettingsLogic.swift`) — флаг читается в точке запуска
  (`ChatPanelView+ExpectedTasks.swift:85-120`), не только в UI.
  При включённом флаге и свободной параллельной ёмкости задача идёт в
  изолированный git worktree (`runWorktreeWorker`), иначе — обычный
  enqueue в диспетчер.
- На диске: git worktree — настоящий каталог рядом с репозиторием
  (механика git), служебных файлов приложения в проект не пишется.

## Вывод аудита

- Все тумблеры со скриншота — реальные, а не декоративные: каждый читается
  в прод-коде (места выше), выключение = другой путь исполнения.
- Главные источники лишних затрат модели: оркестратор (1+ вызов внутренней
  модели на каждый завершённый ход + авто-продолжения) и точечный контекст
  при пустом индексе (один полный скан проекта).
- Главные источники затрат времени: baseline-скан индекса при открытии
  проекта (капы есть) и debounce-перечитка графа после правок.
- Решения «что оставить/выключить по умолчанию» — за владельцем; поведение
  настроек без его «да» не менялось.
