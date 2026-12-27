import Foundation
import Synchronization
#if canImport(Combine)
import Combine
#endif

/// Runtime localization resolver. Returns the string in the current app
/// language, falling back to English when no translation exists.
package enum LocalizationRuntime {
    private static let languageState = Mutex<AppLanguage>(.english)

    /// The current language. Snapshot atomically before resolving a translation.
    package static var currentLanguage: AppLanguage {
        get { languageState.withLock { $0 } }
        set { languageState.withLock { $0 = newValue } }
    }

    /// Кэш разрешённых переводов (S1e): `L.t` зовётся тысячами раз за
    /// проход раскладки, а разрешение каждый раз сканирует enum по
    /// rawValue и ходит по словарям. Ключ — язык + ключ; смена языка
    /// берёт свою запись, поэтому инвалидация не нужна.
    /// Кэш под `Mutex` (книга, п. 4.2).
    private static let translationCache = Mutex<[String: String]>([:])

    /// Потолок кэша: `L.t` иногда зовётся с динамической строкой (имя
    /// файла, текст ошибки), и без потолка такие ключи копились бы до
    /// конца сессии. Статических ключей ~2 тыс. на язык — в потолок
    /// они помещаются; при переполнении кэш просто сбрасывается.
    package static let translationCacheLimit = 8192

    /// Число записей кэша переводов (диагностика/тесты).
    package static var cachedTranslationCount: Int {
        translationCache.withLock { $0.count }
    }

    /// - Input: ключ, язык, замыкание разрешения при промахе.
    /// - Output: перевод (из кэша или свеже разрешённый).
    /// - What: потокобезопасный мемо-изирующий доступ к разрешению;
    ///   при достижении `translationCacheLimit` кэш сбрасывается.
    /// - Dependencies: `translationCache` (`Mutex`); разрешение идёт вне замка.
    private static func cachedTranslation(
        _ key: String, language: AppLanguage, resolve: () -> String
    ) -> String {
        let cacheKey = language.rawValue + "\u{1F}" + key
        if let hit = translationCache.withLock({ $0[cacheKey] }) {
            return hit
        }
        let value = resolve()
        translationCache.withLock { cache in
            if cache.count >= translationCacheLimit {
                cache.removeAll(keepingCapacity: true)
            }
            cache[cacheKey] = value
        }
        return value
    }

    /// - Input: ключ и язык.
    /// - Output: разрешённая строка как раньше (enum → словари → сам ключ).
    /// - What: чистое разрешение без кэша; кэширует вызывающий.
    /// - Dependencies: `AppLocalizationKey`, `AppLocalization`, `russian`.
    private static func resolveLocalized(_ key: String, language: AppLanguage) -> String {
        if let localizationKey = AppLocalizationKey(rawValue: key) {
            return AppLocalization.string(localizationKey, language: language)
        }
        let localized = AppLocalization.string(forEnglish: key, language: language)
        if localized != key || language != .russian {
            return localized
        }
        return russian[key] ?? routingRussian[key] ?? panelsRussian[key]
            ?? streamRussian[key] ?? agentRussian[key] ?? logsRussian[key]
            ?? qualityRussian[key] ?? uxRussian[key] ?? key
    }

    private static let russian: [String: String] = [
        "Create a project": "Создать проект",
        "Create an empty project or set up a project plan": "Создать пустой проект или подготовить план проекта",
        "Empty project": "Пустой проект",
        "Register a folder and start chatting right away — no specification required.": "Зарегистрировать папку и сразу перейти в чат — спецификация не нужна.",
        "Best for existing codebases or quick work: opens an empty chat in the selected folder.": "Подходит для существующих проектов и быстрых задач: открывает пустой чат в выбранной папке.",
        "Project setup": "Подготовка проекта",
        "Answer a few questions and get a clear plan before coding.": "Ответьте на несколько вопросов и получите понятный план до начала работы.",
        "Choose a planning model and a coding model, answer questions, and get a versioned specification. Chat opens when the plan is ready.": "Выберите модели для плана и кода, ответьте на вопросы и получите версионируемое ТЗ. Чат откроется, когда план будет готов.",
        "Finish project setup before chat opens.": "Перед началом чата завершите подготовку проекта.",
        "Next: choose models, describe the project and answer questions. Chat opens when setup is finished.": "Далее: выберите модели, опишите проект и ответьте на вопросы. Чат откроется после завершения подготовки.",
        "Step 1 of 4": "Шаг 1 из 4",
        "Describe the project. The questions, checklist and task breakdown build on this setup.": "Опишите проект. На основе этих данных модель задаст вопросы, соберёт чеклист и разобьёт работу на задачи.",
        "Project models": "Модели проекта",
        "Planning model": "Модель для плана",
        "Asks questions and writes the specification and task breakdown.": "Задаёт вопросы, составляет ТЗ и разбивает работу на задачи.",
        "Coding model": "Модель для кода",
        "Implements one task at a time using the specification.": "Выполняет по одной задаче за раз, опираясь на ТЗ.",
        "Configure models…": "Настроить модели…",
        "No models available": "Нет доступных моделей",
        "Choose model": "Выберите модель",
        "Manage models": "Управлять моделями",
        "Project description": "Описание проекта",
        "Goal": "Цель",
        "What should this project do, and for whom?": "Что должен делать проект и для кого?",
        "Technologies": "Технологии",
        "Languages, frameworks, storage, target platform…": "Языки, фреймворки, хранилище, целевая платформа…",
        "Constraints": "Ограничения",
        "Deadlines, compatibility, security, things that must not change…": "Сроки, совместимость, безопасность, то, что нельзя менять…",
        "Save draft": "Сохранить черновик",
        "Finish setup": "Завершить подготовку",
        "Saving…": "Сохранение…",
        "Saved": "Сохранено",
        "Could not save the draft. Check the project database.": "Не удалось сохранить черновик. Проверьте базу проекта.",
        "Setup progress": "Готовность проекта",
        "Planning and coding models": "Модели для плана и кода",
        "Project questions": "Вопросы о проекте",
        "Specification": "Спецификация",
        "Task breakdown": "Разбиение на задачи",
        "Answer the project questions": "Ответьте на вопросы о проекте",
        "Create the specification from your answers": "Составьте ТЗ по ответам",
        "Break the specification into tasks": "Разбейте ТЗ на задачи",
        "Next setup step": "Следующий шаг подготовки",
        "Choose both models": "Выберите обе модели",
        "Goal and technologies are required": "Нужны цель и технологии",
        "Chat opens after you finish setup for this project.": "Чат откроется после завершения подготовки проекта.",
        "Finish setup and open chat?": "Завершить подготовку и открыть чат?",
        "Your progress stays saved. You can come back to setup later; chat will open now.": "Прогресс сохранится. Вы сможете вернуться к подготовке позже; чат откроется сразу.",
        "Could not save the project. Try again.": "Не удалось сохранить проект. Попробуйте ещё раз.",
        "Could not open the project database.": "Не удалось открыть базу проекта.",
        "Setup": "Настройка",
        "Questions": "Вопросы",
        "Tasks": "Задачи",
        "Ready": "Готово",
        "The model asks one question at a time. Every question and answer is saved with the project.": "Модель задаёт по одному вопросу. Каждый вопрос и ответ сохраняются в проекте.",
        "Your answers become a versioned specification. Edit it before breaking the work into tasks if needed.": "Ответы превращаются в версионируемое ТЗ. При необходимости отредактируйте его перед разбиением на задачи.",
        "The specification is split into tasks with dependencies and clear completion criteria.": "ТЗ разбивается на задачи с зависимостями и понятными критериями готовности.",
        "The specification and task breakdown are ready. Finish setup to open chat.": "ТЗ и разбиение на задачи готовы. Завершите подготовку, чтобы открыть чат.",
        "Continue to questions": "Перейти к вопросам",
        "Unfinished steps stay saved. You can come back later; chat will open now.": "Незавершённые шаги сохранятся. Вы сможете вернуться позже; чат откроется сразу.",
        "Preparing the first question…": "Готовим первый вопрос…",
        "The model is thinking…": "Модель обдумывает ответ…",
        "Questions complete": "Вопросы завершены",
        "This is what I understood must be built. If something is missing or wrong, tell me what to clarify.": "Вот что я понял: это и нужно сделать. Если что-то упущено или понято неверно — напишите, что уточнить.",
        "What should be clarified?": "Что уточнить?",
        "Clarify": "Уточнить",
        "Working…": "Идёт работа…",
        "Continue to tasks": "Перейти к задачам",
        "Open this step": "Открыть этот шаг",
        "That step unlocks after the previous ones are complete": "Этот шаг откроется после завершения предыдущих",
        "The interview did not start. Check the planning model and try again.": "Интервью не началось. Проверьте модель планирования и попробуйте снова.",
        "Retry": "Повторить",
        "Create specification": "Составить ТЗ",
        "Question": "Вопрос",
        "Your answer…": "Ваш ответ…",
        "Send": "Отправить",
        "Technical specification": "Техническое задание",
        "The model will write a versioned specification from your answers.": "Модель составит версионируемое ТЗ по вашим ответам.",
        "Save as new version": "Сохранить как новую версию",
        "Regenerate": "Сформировать заново",
        "Break into tasks": "Разбить на задачи",
        "Split the approved specification into tasks that can be checked independently. This step does not write code.": "Разбейте утверждённое ТЗ на задачи, которые можно проверить по отдельности. Код на этом шаге не пишется.",
        "Finish and open chat": "Завершить и открыть чат",
        "Completion criteria": "Критерии готовности",
        "Pending": "Ожидает",
        "Running": "Выполняется",
        "Done": "Готово",
        "Failed": "Ошибка",
        "Blocked": "Заблокировано",
        "Skipped": "Пропущено",
        "Start coding": "Начать кодирование",
        "Open coding chat": "Открыть чат задачи",
        "Mark done": "Отметить готовой",
        "Mark failed": "Отметить ошибкой",
        "Waiting for dependencies": "Ожидает зависимостей",
        "No coding chat yet": "Чат задачи ещё не создан",
        "Project tasks": "Задачи проекта",
        "Depends on": "Зависит от",
        "Plan ready": "План готов",
        "tasks": "задач",
        "Chat opens when setup is finished. The specification and all its versions stay in this project.": "Чат откроется после завершения подготовки. ТЗ и все его версии останутся в проекте.",
        "Specification version": "Версия ТЗ",
        "No models configured": "Модели не настроены",
        "Open settings": "Открыть настройки",
        "Add a provider or connect a local model before choosing the planning and coding models.": "Добавьте провайдера или подключите локальную модель, прежде чем выбирать модели для плана и кода.",
        "New task": "Новая задача",
        "New window": "Новое окно",
        "This chat is running in another window": "В этом чате идёт работа в другом окне",
        "New chat without a project": "Новый чат без проекта",
        "No project": "Без проекта",
        "Chats that are not tied to a project folder": "Чаты, не привязанные к папке проекта",
        "Search": "Поиск",
        "Overview": "Обзор",
        "Workspaces": "Проекты",
        "No tasks yet": "Пока нет задач",
        "Notifications": "Уведомления",
        "No notifications": "Нет уведомлений",
        "Task completions and system alerts will appear here.": "Здесь будут уведомления о завершении задач и системных событиях.",
        "Archived projects": "Архивные проекты",
        "No archived projects": "Нет архивных проектов",
        "Open full storage panel": "Открыть полную панель хранилища",
        "Esc to close": "Esc для закрытия",
        "Settings": "Настройки",
        "Loading older messages...": "Загрузка старых сообщений...",
        "Thinking": "Думаю...",
        "Stop (⌃C)": "Стоп (⌃C)",
        "Close": "Закрыть",
        "Clear all": "Очистить все",
        "Remove": "Удалить",
        "Keep": "Оставить",
        "Open folder": "Открыть папку",
        "Show in Finder": "Показать в Finder",
        "Web providers (browser)": "Веб-провайдеры (браузер)",
        "System prompt": "Системный промпт",
        "Custom models": "Свои модели",
        "Managed browser": "Управляемый браузер",
        "Existing Chrome (cookies)": "Существующий Chrome (cookies)",
        "Add": "Добавить",
        "Templates": "Шаблоны",
        "Changes": "Изменения",
        "No changes": "Нет изменений",
        "Enter a name for the new branch. Current branch:": "Введите имя новой ветки. Текущая ветка:",
        "Title": "Заголовок",
        "Description (optional)": "Описание (необязательно)",
        "Back": "Назад",
        "New Project": "Новый проект",
        "Project Name": "Имя проекта",
        "Folder": "Папка",
        "Create Project": "Создать проект",
        "Choose folder": "Выбрать папку",
        "Projects": "Проекты",
        "Terminal": "Терминал",
        "myCoder": "myCoder",
        "Library": "Библиотека",
        "Code preview": "Превью кода",
        "Model settings": "Настройки моделей",
        "Providers & models": "Провайдеры и модели",
        "Add provider": "Добавить провайдер",
        "Providers": "Провайдеры",
        "Details": "Подробности",
        "Base URL": "Базовый URL",
        "API Key": "API ключ",
        "Enable function/tool calling support": "Включить поддержку вызова функций/инструментов",
        "Enable Agent Coder Protocol": "Включить Agent Coder Protocol",
        "Tools unavailable for current model": "Инструменты недоступны для текущей модели",
        "Models": "Модели",
        "Test Connection": "Проверить подключение",
        "Skills": "Навыки",
        "Installed": "Установлено",
        "MCP Servers": "MCP серверы",
        "Configured": "Настроено",
        "Plugins": "Плагины",
        "Commands": "Команды",
        "Indexing": "Индексация",
        "Codebase": "Кодовая база",
        "Storage & Database": "Хранилище и база данных",
        "Usage": "Использование",
        "Auto-archive": "Автоархивация",
        "Archive after:": "Архивировать через:",
        "Cleanup": "Очистка",
        "Delete chats older than:": "Удалить чаты старше:",
        "Storage quota exceeded": "Квота хранилища превышена",
        "No projects registered yet.": "Пока нет зарегистрированных проектов.",
        "Archived": "Архивные",
        "Orphaned (path missing)": "Осиротевшие (путь отсутствует)",
        "No usage data for the selected period.": "Нет данных об использовании за выбранный период.",
        "Local providers": "Локальные провайдеры",
        "Confirm and add": "Подтвердить и добавить",
        "No providers configured": "Нет настроенных провайдеров",
        "No parameters available": "Нет доступных параметров",
        "Model Details": "Подробности модели",
        "Configuration": "Конфигурация",
        "Remove provider": "Удалить провайдер",
        "Select": "Выбрать",
        "Parameters": "Параметры",
        "Copy info": "Копировать информацию",
        "Cannot preview image": "Невозможно просмотреть изображение",
        "Image Preview": "Превью изображения",
        "View image": "Просмотреть изображение",
        "Switch to Plan agent": "Переключить на агент Планирования",
        "Connect the local agent or add a custom provider": "Подключите локального агента или добавьте своего провайдера",
        "Custom": "Свой",
        "Select a provider first": "Сначала выберите провайдер",
        "No models for this provider": "Нет моделей для этого провайдера",
        "Remote connection": "Удалённое подключение",
        "Connect to a local agent instance on another host.": "Подключиться к локальному агенту на другом хосте.",
        "Plan mode is unavailable for the selected provider/model.": "Режим планирования недоступен для выбранного провайдера/модели.",
        "Stop generation": "Остановить генерацию",
        "Tools unavailable for the current model or provider.": "Инструменты недоступны для текущей модели или провайдера.",
        "Tool-call delay: %d ms": "Задержка вызова инструментов: %d мс",
        "Keep-alive: %ds": "Поддержание связи: %dс",
        "Uninstalled %d": "Удалено %d",
        "This deletes": "Это удалит",
        "from": "из",
        "and its registry entry. This cannot be undone.": "и его запись в реестре. Это нельзя отменить.",
        "Uninstall": "Удалить",
        "Install": "Установить",
        "Configure": "Настроить",
        "Enable": "Включить",
        "Disable": "Отключить",
        "Edit": "Редактировать",
        "Find new path…": "Найти новый путь…",
        "Delete project (requires typing its name)": "Удалить проект (требует ввода имени)",
        "Delete Old": "Удалить старые",
        "Delete Archived": "Удалить архивные",
        "Compress": "Сжать",
        "Export": "Экспорт",
        "Import": "Импорт",
        "Vacuum": "VACUUM",
        "Audit Log": "Журнал аудита",
        "Refresh": "Обновить",
        "Log in": "Войти",
        "Refresh models": "Обновить модели",
        "Refresh effort": "Обновить усилие",
        "Save": "Сохранить",
        "Cancel": "Отмена",
        "Clear": "Очистить",
        "All": "Все",
        "Has sessions": "Есть сессии",
        "Empty": "Пустые",
        "Name A–Z": "Имя А–Я",
        "Name Z–A": "Имя Я–А",
        "Recent use": "Недавние",
        "Task count": "По задачам",
        "Sort workspaces": "Сортировать проекты",
        "Filter workspaces": "Фильтровать проекты",
        "Toggle list/grid view": "Переключить вид списка/сетки",
        "All workspaces": "Все проекты",
        "Notifications (%d unread)": "Уведомления (%d непрочитано)",
        "Close (Esc)": "Закрыть (Esc)",
        "Esc": "Esc",
        "Bulk-archive projects not opened in the selected number of days (plan Раздел 8 п.25)": "Массовая архивация проектов, не открывавшихся в течение выбранного количества дней",
        "Delete record (requires typing its name)": "Удалить запись (требует ввода имени)",
        "Compress this project's database (VACUUM)": "Сжать базу данных этого проекта (VACUUM)",
        "Export this project's database + snapshots as a .zip backup": "Экспортировать базу данных + снимки этого проекта как .zip бэкап",
        "Restore this project's database + snapshots from a .zip backup": "Восстановить базу данных + снимки этого проекта из .zip бэкапа",
        "Web provider error:": "Ошибка веб-провайдера:",
        "Model note:": "Примечание о модели:",
                "Effort note:": "Примечание об усилии:",
                "Context usage": "Заполнение контекста",
        "Previous message": "Предыдущее сообщение",
        "Next message": "Следующее сообщение",
        "Used": "Использовано",
        "Window": "Окно",
        "Remaining": "Осталось",
        "Load": "Загрузка",
        "Pin project to top": "Закрепить проект сверху",
        "Unpin project": "Открепить проект",
        "Pin chat to top": "Закрепить чат сверху",
        "Unpin chat": "Открепить чат",
        "No workspaces": "Нет проектов",
        "No matching workspaces": "Нет подходящих проектов",
        "Add NVIDIA": "Добавить NVIDIA",
        "Model ID": "ID модели",
        "Rename model": "Переименовать модель",
        "Disable model": "Отключить модель",
        "Enable model": "Включить модель",
        "Show all models (%d)": "Показать все модели (%d)",
        "Show fewer models": "Показать меньше моделей",
        "Free tier": "Бесплатный тариф",
        "Open with": "Открыть в",
        "Open in Finder": "Открыть в Finder",
        "Default application": "Приложение по умолчанию",
        "Reveal in Finder": "Показать в Finder",
        "Subagent": "Субагент",
        "Clone model": "Клонировать модель",
        "Add custom model": "Добавить модель",
        "No models are available": "Нет доступных моделей",
        "Enable a provider or connect a local model before choosing the planning and coding models.": "Включите провайдера или подключите локальную модель, прежде чем выбирать модели для плана и кода.",
        "Hover over a model to see its details.": "Наведите на модель, чтобы увидеть её параметры.",
        "Context window": "Контекстное окно",
        "Max output": "Максимум вывода",
        "Cost": "Стоимость",
        "Capabilities": "Возможности",
        "Reasoning": "Рассуждения",
        "Vision": "Изображения",
        "Tools": "Инструменты",
        "Planning": "Планирование",
        "Image generation": "Генерация изображений",
        "Yes": "Да",
        "No": "Нет",
        "Not reported": "Не указано",
        "tokens": "токенов",
        "estimated": "оценка",
        "Free": "Бесплатно",
        "Cloud": "Облако",
        "Local": "Локально",
        "per 1M tokens": "за 1 млн токенов",
        "input per 1M tokens": "вход за 1 млн токенов",
        "output per 1M tokens": "выход за 1 млн токенов",
        "LSP — Language Servers": "LSP — языковые серверы",
        "Language servers work like an IDE: they check syntax and types, report errors and warnings after every edit, and answer go-to-definition, find references, hover and autocomplete requests. The agent uses them automatically and can call the lsp tool explicitly.": "Языковые серверы работают как в IDE: проверяют синтаксис и типы, показывают ошибки и предупреждения после каждой правки, а также отвечают на запросы «перейти к определению», «найти ссылки», «подсказка» и «автодополнение». Агент использует их автоматически и может вызывать инструмент lsp явно.",
        "Chat": "Чат",
        "Copy or save the chat — 8 formats": "Скопировать или сохранить чат — 8 форматов",
        "Copy — text, no tool results": "Копировать — текст без результатов инструментов",
        "Copy — text with tool calls, no results": "Копировать — текст с вызовами инструментов, без результатов",
        "Copy — text with tool results": "Копировать — текст с результатами инструментов",
        "Copy — full JSON": "Копировать — полный JSON",
        "Save — text with results (.txt)": "Сохранить — текст с результатами (.txt)",
        "Save — Markdown with results (.md)": "Сохранить — Markdown с результатами (.md)",
        "Save — JSON with results (.json)": "Сохранить — JSON с результатами (.json)",
        "Save — HTML book with results (.html)": "Сохранить — HTML-книга с результатами (.html)",
        "Nothing to export in this chat yet.": "В этом чате пока нечего экспортировать.",
        "Saved %@": "Сохранено: %@",
        "Could not save the chat: %@": "Не удалось сохранить чат: %@",
        "Could not save this chat’s project binding. Try again.": "Не удалось привязать чат к проекту. Попробуйте ещё раз.",
        "Provider cut the reply at its output limit (%@ tokens): the unfinished tool call was not executed, the model was asked to write in parts": "Провайдер оборвал ответ на лимите вывода (%@ токенов): незаконченный вызов инструмента не исполнен, модель попросили писать по частям",
        "Request failed: %@ — retry %@ of %@ in %@ s": "Ошибка запроса: %@ — повтор %@ из %@ через %@ с",
        "Request failed: %@ — attempt %@ in %@ s, retries until Stop":
            "Ошибка запроса: %@ — попытка %@ через %@ с, повторяю до «Стоп»",
        "provider says reset in %@ (not used, checking every 5 min)":
            "провайдер заявляет сброс через %@ (не используем, проверка каждые 5 мин)",
        "Waiting for your approval: %@": "Жду вашего одобрения: %@",
        "Generation log": "Консоль чата",
        "Provider cache report (recent captured events)": "Отчёт провайдера о кэше (последние записанные события)",
        "No usable provider usage recorded": "Нет пригодных записанных данных провайдера",
        "Event %@ · Response ID: %@": "Событие %@ · ID ответа: %@",
        "Read from cache: %@ · Input: %@ · Reported cost (USD): %@":
            "Из кэша: %@ · Вход: %@ · Стоимость по данным провайдера (USD): %@",
        "No events": "Событий нет",
        "Filter…": "Фильтр…",
        "Running…": "Выполняется…",
        "Idle": "Ожидание",
        "Log level": "Уровень логов",
        "Info — normal events and errors": "Info — обычные события и ошибки",
        "Debug — adds noisy streaming diagnostics": "Debug — добавляет шумную диагностику стрима",
        "Open Logs Folder": "Открыть папку логов",
        "Log files are capped at 10 MB each; at most five files (50 MB) per log.":
            "Каждый лог ограничен 10 МБ; на один лог — не больше пяти файлов (50 МБ).",
    ]

    /// - Input: ключ.
    /// - Output: локализованная строка.
    /// - What: делегирует перегрузке с текущим языком.
    /// - Dependencies: `currentLanguage`.
    package static func t(_ key: String) -> String {
        t(key, language: currentLanguage)
    }

    /// Explicit-language variant for pure formatters and isolated tests.
    /// - Input: `key` — String, `language` — AppLanguage
    /// - Output: String
    /// - What: Explicit-language variant for pure formatters and isolated tests.
    /// - Dependencies: `AppLanguage`
    package static func t(_ key: String, language: AppLanguage) -> String {
        cachedTranslation(key, language: language) {
            resolveLocalized(key, language: language)
        }
    }

    /// - Input: ключ и вариадические аргументы.
    /// - Output: локализованная строка.
    /// - What: делегирует перегрузке с массивом аргументов.
    /// - Dependencies: `t(key:arguments:)`.
    package static func t(_ key: String, _ args: CVarArg...) -> String {
        t(key, arguments: args)
    }

    /// - Input: ключ и аргументы формата.
    /// - Output: локализованная строка с подставленными аргументами.
    /// - What: берёт перевод из кэша (или резолвит) и форматирует.
    /// - Dependencies: `cachedTranslation`, `resolveLocalized`, `currentLanguage`.
    package static func t(_ key: String, arguments args: [CVarArg]) -> String {
        let language = currentLanguage
        let localizedFormat = cachedTranslation(key, language: language) {
            resolveLocalized(key, language: language)
        }
        return String(format: localizedFormat, arguments: args)
    }
}

// Shorthand for localized strings.
package enum L {
    /// - Input: ключ.
    /// - Output: локализованная строка.
    /// - What: делегирует основной перегрузке.
    /// - Dependencies: `LocalizationRuntime.t(key)`.
    package static func t(_ key: String) -> String { LocalizationRuntime.t(key) }
    /// - Input: ключ и вариадические аргументы.
    /// - Output: локализованная строка.
    /// - What: делегирует перегрузке с массивом аргументов.
    /// - Dependencies: `LocalizationRuntime.t(_:arguments:)`.
    package static func t(_ key: String, _ args: CVarArg...) -> String {
        LocalizationRuntime.t(key, arguments: args)
    }
    /// - Input: ключ.
    /// - Output: локализованная строка.
    /// - What: разворачивает rawValue и текущий язык.
    /// - Dependencies: `AppLocalizationKey`, `currentLanguage`.
    package static func t(_ key: AppLocalizationKey) -> String {
        LocalizationRuntime.t(key.rawValue, language: LocalizationRuntime.currentLanguage)
    }
    /// - Input: ключ и аргументы.
    /// - Output: локализованная строка.
    /// - What: разворачивает rawValue и передаёт аргументы.
    /// - Dependencies: `AppLocalizationKey`, `LocalizationRuntime.t(_:arguments:)`.
    package static func t(_ key: AppLocalizationKey, _ args: CVarArg...) -> String {
        LocalizationRuntime.t(key.rawValue, arguments: args)
    }
}
