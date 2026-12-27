import Foundation

/// Русские строки панели маршрутизации (S12, owner 2026-12-12): имена ролей,
/// подписи панели и тексты карточек-пояснений `ModelRoutingInfoTopic`.
/// Подключены в `LocalizationRuntime.t` после основного словаря.
extension LocalizationRuntime {
    package static let routingRussian: [String: String] = [
        "Retry now": "Повторить сейчас",
        "Request routing": "Маршрутизация запроса",
        "Context research": "Сбор контекста",
        "Execution": "Выполнение",
        "Review": "Ревью",
        "Correction": "Исправление",
        "Summary / handoff": "Сжатие / передача",
        "Vision / OCR": "Зрение / OCR",
        "Final response": "Итоговый ответ",
        "Scope": "Область",
        "Turn chain": "Цепочка хода",
        "Roles": "Роли",
        "Other roles": "Другие роли",
        "main · %@": "основная · %@",
        "Main model (%@)": "Основная модель (%@)",
        "Search models": "Поиск модели",
        "No models found": "Ничего не найдено",
        "Loading…": "Загрузка…",
        "What is this?": "Что это?",
        "Routing journal (%d)": "Журнал маршрута (%d)",
        "Recorded route roles and assignments are not independent proof of work or review.":
            "Записанные роли и назначения маршрута не являются независимым доказательством выполнения или ревью.",
        "No route records for this chat": "Нет записей маршрута для этого чата",
        "Showing latest %d records": "Показаны последние %d записей",
        "Route completion recorded": "Завершение записано",
        "Route error recorded": "Ошибка записана",
        "No terminal route record": "Итог не записан",
        "Recorded route node ID": "Записанный ID узла маршрута",
        "Recorded start (UTC)": "Записанное начало (UTC)",
        "Recorded end (UTC)": "Записанное окончание (UTC)",
        "Recorded wall interval": "Интервал между записанными датами",
        "Recorded cache observations (bounded event preview; attempt unknown)":
            "Записанные наблюдения о кэше (ограниченный просмотр событий; попытка неизвестна)",
        "No usable recorded cache observations in this preview":
            "Нет пригодных записанных наблюдений о кэше в этом просмотре",
        "Recorded response event %@ · Cache read: %@ · Input: %@ · Reported cost (USD): %@":
            "Записанное событие ответа %@ · Из кэша: %@ · Вход: %@ · Стоимость по данным провайдера (USD): %@",
        "Part of the recorded error reason is omitted": "Часть записанной причины ошибки не показана",
        "Read recorded file journal": "Прочитать журнал записанных файловых операций",
        "Recorded chronology": "Записанная хронология",
        "Route and file records were captured separately for this chat. File records only have second precision, so their order relative to route events in that second is unknown. The timeline does not prove cause, actor or success.":
            "Записи маршрута и файлов прочитаны отдельно для этого чата. Время файловых записей известно только до секунды, поэтому их порядок относительно событий маршрута в ту же секунду неизвестен. Хронология не доказывает причинную связь, исполнителя или успех.",
        "At most 50 supplied route records and 50 recorded file operations are included.":
            "Включено не более 50 переданных записей маршрута и 50 записанных файловых операций.",
        "No dated or undated records supplied": "Нет переданных записей с известной или неизвестной датой",
        "Records without a known timestamp": "Записи с неизвестным временем",
        "Some recorded entries are limited or omitted": "Некоторые записанные сведения ограничены или пропущены",
        "Recorded route start": "Начало маршрута записано",
        "Recorded file journal unavailable for this chat": "Журнал записанных файловых операций недоступен для этого чата",
        "Recorded operations are not proof of the current file, actor, commit or publication.":
            "Записанные операции не доказывают текущее состояние файла, исполнителя, коммит или публикацию.",
        "No visible recorded file operations": "Нет отображаемых записанных файловых операций",
        "Only latest 50 recorded file operations are shown": "Показаны только последние 50 записанных файловых операций",
        "Some recorded paths are unavailable or outside this project": "Некоторые записанные пути недоступны или находятся вне этого проекта",
        "Recorded file write": "Записанная операция записи файла",
        "Recorded file append": "Записанная операция добавления в файл",
        "Recorded file edit": "Записанная операция изменения файла",
        "Recorded operation time (UTC)": "Время записи операции (UTC)",
        "Journal entry created (UTC)": "Время создания записи журнала (UTC)",
        "Stored undo flag at read (not current availability, permission or result)":
            "Флаг отмены в записи при чтении (не текущая доступность, разрешение или результат)",
        "1 (set)": "1 (установлен)",
        "0 (not set)": "0 (не установлен)",
        "Recorded same-chat message ID": "Записанный ID сообщения этого чата",
        "Read stored memory for this chat": "Прочитать сохранённую память этого чата",
        "Stored memory unavailable for this chat": "Сохранённая память этого чата недоступна",
        "Only stored records with an existing source message in this chat are shown.":
            "Показаны только сохранённые записи с существующим сообщением-источником в этом чате.",
        "Source metadata is read from the existing message, which may have changed. It does not prove the statement's author, outcome or use in a request.":
            "Метаданные взяты из существующего сообщения, которое могло измениться. Они не доказывают автора утверждения, подтверждённый исход или использование в запросе.",
        "No stored memory with a known source in this chat": "Нет сохранённых записей с известным источником в этом чате",
        "Limited to the latest 50 matching stored records": "Не более последних 50 подходящих сохранённых записей",
        "Some source identities were invalid and omitted": "Некоторые идентификаторы источников недействительны и пропущены",
        "Stored category: fact": "Записанная категория: факт",
        "Stored category: decision": "Записанная категория: решение",
        "Stored category: preference": "Записанная категория: предпочтение",
        "Stored category: task": "Записанная категория: задача",
        "Stored category": "Записанная категория",
        "User message": "Сообщение пользователя",
        "Assistant message": "Сообщение ассистента",
        "System message": "Системное сообщение",
        "Stored preview shortened": "Просмотр сохранённой записи сокращён",
        "Stored preview unavailable or beyond byte limit": "Просмотр сохранённой записи недоступен или превышает лимит байт",
        "Existing stored source message role": "Роль существующего сохранённого сообщения-источника",
        "Recorded source message ID": "Записанный ID сообщения-источника",
        "Existing stored source message time (UTC)": "Время существующего сохранённого сообщения-источника (UTC)",
        "Memory record created (UTC)": "Запись памяти создана (UTC)",
        "Memory record updated (UTC)": "Запись памяти обновлена (UTC)",
        "Verified outcome": "Подтверждённый исход",
        "Single model: every step uses the model chosen in the composer.":
            "Единая модель: все шаги идут на модель из панели ввода.",
        "Per-role routes: each step of the chain gets its own provider and model.":
            "Маршруты по ролям: у каждого шага цепочки свой провайдер и модель.",
        "A role without its own model uses the main one.":
            "Роль без своей модели работает на основной.",
        "No hidden fallback: if a role's model is unavailable, the turn stops with a clear error.":
            "Скрытой подмены нет: если модель роли недоступна, ход остановится с понятной ошибкой.",
        "Project: the routes apply to every chat in this project.":
            "Проект: маршруты действуют во всех чатах проекта.",
        "Chat: the routes apply only to this chat and override the project.":
            "Чат: маршруты только для этого чата и важнее проектных.",
        "Steps of one turn in the current mode. Review and correction repeat up to 2 times.":
            "Шаги одного хода в текущем режиме. Ревью и исправление повторяются до 2 раз.",
        "Shows which model ran each step of the last routed turn, with tokens and errors.":
            "Показывает, какая модель выполнила каждый шаг хода, с токенами и ошибками.",
        "Reads your message and decides what kind of work it is.": "Читает запрос и решает, какая это работа.",
        "Runs first in every turn.": "Запускается первой в каждом ходе.",
        "A small fast model is enough.": "Хватит маленькой быстрой модели.",
        "Breaks the task into steps and sets acceptance criteria.":
            "Разбивает задачу на шаги и задаёт критерии готовности.",
        "Runs in Build and Plan modes before any work.": "Работает в режимах Build и Plan до начала работы.",
        "Pick a model that reasons well.": "Нужна модель, которая хорошо рассуждает.",
        "Gathers files, symbols and facts the task needs.": "Собирает файлы, символы и факты для задачи.",
        "Runs after planning, before execution.": "Работает после плана, перед выполнением.",
        "Needs tool calls; a fast model with a long context fits.":
            "Нужны вызовы инструментов; подойдёт быстрая модель с длинным контекстом.",
        "Edits code, runs tools and writes the working answer.":
            "Правит код, запускает инструменты и пишет рабочий ответ.",
        "The main step of the turn.": "Главный шаг хода.",
        "Use your strongest coding model with tool calls.":
            "Ставьте самую сильную модель для кода с вызовами инструментов.",
        "Checks the changes, tests and risks independently.": "Независимо проверяет правки, тесты и риски.",
        "Runs after execution; findings go to correction.":
            "Работает после выполнения; замечания уходят на исправление.",
        "A different model than execution catches more mistakes.":
            "Другая модель, не та что на выполнении, ловит больше ошибок.",
        "Fixes exactly what review found.": "Исправляет ровно то, что нашло ревью.",
        "Runs only when review has findings, up to 2 cycles.":
            "Запускается только при замечаниях ревью, до 2 циклов.",
        "Usually the same model as execution.": "Обычно та же модель, что на выполнении.",
        "Summarizes long history so later calls fit the context.":
            "Сжимает длинную историю, чтобы следующие вызовы влезли в контекст.",
        "Runs when the chat gets long or work is handed off.":
            "Запускается, когда чат длинный или работа передаётся дальше.",
        "A cheap model with a long context fits.": "Подойдёт дешёвая модель с длинным контекстом.",
        "Reads images and screenshots, including text on them.":
            "Читает картинки и скриншоты, включая текст на них.",
        "Runs only when you attach images and the main model can't see them.":
            "Запускается, только если есть картинки, а основная модель их не видит.",
        "Needs a model with the vision badge.": "Нужна модель со значком vision.",
        "Writes the answer you see from the work done, without inventing anything.":
            "Пишет ответ, который вы видите, из сделанной работы, ничего не придумывая.",
        "Runs last in every turn.": "Запускается последней в каждом ходе.",
        "Pick a model that writes clearly in your language.": "Нужна модель, которая понятно пишет на вашем языке.",
        "Tool calls": "Вызов инструментов",
        "Writes one correct tool call when the working model only announced an action or broke the call format.":
            "Пишет один правильный вызов инструмента, когда рабочая модель только объявила действие или сломала формат вызова.",
        "Runs only when that happens, inside execution and correction.":
            "Запускается только в этом случае, внутри выполнения и исправления.",
        "A free tool-call model fits, e.g. OpenRouter scaledown/toolcall:free.":
            "Подойдёт бесплатная модель вызова инструментов, например OpenRouter scaledown/toolcall:free.",
        "The execution model is not on an OpenAI-compatible provider, so the router ran as text only, without files and commands.":
            "Модель исполнителя не на OpenAI-совместимом провайдере, поэтому роутер отработал только текстом, без файлов и команд.",
        "Review found problems, the correction model is fixing them:":
            "Ревью нашло проблемы, модель исправления их чинит:",
        "Review still has findings after the correction limit:":
            "После всех исправлений у ревью остались замечания:",
        "Router: split the turn between role models": "Роутер: делить ход между моделями ролей",
        "Planner and reviewer read the project, executor gets files and commands":
            "Планировщик и ревьюер читают проект, исполнитель получает файлы и команды",
        "Roles in the chain": "Роли в цепочке",
        "Planner + executor": "Планировщик + исполнитель",
        "All roles": "Все роли",
        "This mode cannot run without this role": "Без этой роли режим не работает",
        "Model rotation": "Ротация моделей",
        "The model selected for the turn is tried first. Drag to change backup priority for the next request. Unavailable models are checked after 5 minutes, regardless of the provider’s reset time. Stop cancels the wait.":
            "Сначала используется модель, выбранная для хода. Перетащите резервные модели, чтобы изменить их приоритет со следующего запроса. Повторная проверка через 5 минут независимо от срока провайдера. «Стоп» отменяет ожидание.",
        "Key rejected — checking in %@": "Ключ не принят — проверка через %@",
        "Model not found — checking in %@": "Модель не найдена — проверка через %@",
        "Unavailable — checking in %@": "Недоступна — проверка через %@",
        "Add model": "Добавить модель",
        "Move up": "Выше",
        "Model %@ hit its limit, continuing on %@": "Модель %@ упёрлась в лимит, продолжаю на %@",
        "Model %@ keeps failing, continuing on %@": "Модель %@ раз за разом выдаёт ошибку, продолжаю на %@",
        "Model %@ refused the request, continuing on %@": "Модель %@ отклонила запрос, продолжаю на %@",
        "All models are unavailable, next check at %@": "Все модели недоступны, следующая проверка в %@",
        "Model %@: provider says the limit resets in %@ (not used, checking every 5 min)":
            "Модель %@: провайдер заявляет сброс лимита через %@ (не используем, проверка каждые 5 мин)",
        "Model %@ rejected the request size, resending with a smaller max_tokens":
            "Модель %@ отвергла размер запроса, отправляю снова с меньшим max_tokens",
        "Model %@: %@ — attempt %@ in %@ s": "Модель %@: %@ — попытка %@ через %@ с",
        "Switched from %@ to %@ by model priority": "По приоритету моделей переключился с %@ на %@",
        "Model %@ works again, switched back from %@": "Модель %@ снова отвечает, вернулся на неё с %@",
        "Model %@: limit pause is over, checking it with this request":
            "Модель %@: пауза после лимита кончилась, проверяю её этим запросом",
        "Ready to check on the next request": "Проверка при следующем запросе",
        "In limit — checking in %@": "В лимите — проверка через %@",
        "provider: reset in %@ (not used)": "провайдер: сброс через %@ (не используется)",
        "no recent answer": "Недавних ответов нет",
        "working": "Работает",
        "limit, check in %@": "Лимит, проверка через %@",
        "Limit reached; awaiting a fresh provider response": "Лимит, ждём нового ответа провайдера",
        "provider reported reset at %@ (not used)": "провайдер указал время сброса: %@ (не используется)",
        "API key rejected": "Ключ API не принят",
        "unavailable: %@": "Недоступен: %@",
        "Working": "Работает",
        "current": "текущая",
        "Primary for this turn": "Основная для этого хода",
        "Selected model": "Выбрана в панели ввода",
        "answered last": "ответила последней",
        "Drag to reorder": "Перетащите, чтобы изменить порядок",
        "Rotation does not work for this transport yet": "Для этого транспорта ротация пока не работает"
    ]
}
