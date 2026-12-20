import Foundation

import MyCoderCore
import MyCoderStorage
/// Состояние одной фоновой команды (терминал).
package struct BackgroundCommandTask: Identifiable, Equatable, Sendable {
    package enum State: String, Sendable {
        case running
        case completed
        case terminated
    }

    package let id: String
    package let command: String
    package let workingDirectory: String
    /// Chat that started the command. The right-panel terminal shows only the
    /// commands of the open chat (user directive 2026-11-13); nil is kept for
    /// legacy callers that do not belong to a chat.
    package let sessionID: String?
    package let createdAt: Date
    package var state: State = .running
    package var output: String = ""
    package var exitCode: Int?
    package var finishedAt: Date?
    /// Результат уже вернулся модели как ответ синхронного run_command:
    /// повторная инъекция «фоновый результат» дублировала вывод (живой
    /// экспорт 2026-12-12: каждая команда шла вторым спойлером
    /// `background_result`, модель видела итог дважды).
    package var deliveredInline = false
    /// Вывод, накопленный, пока команда ещё идёт (T9, ревью 2026-12-13):
    /// панель «Терминал» показывает только активные команды, а `output`
    /// заполнялся лишь по завершении — раскрытая строка была пустой.
    package var liveOutput: String = ""
    /// Вывод окончательно подмешан `complete()` из пайпов процесса.
    /// `exitCode` становится не-nil раньше (в `markTerminated` при отмене),
    /// и без этого флага ожидание возвращало задачу до слияния вывода —
    /// «wait_background» видела пустой результат вместо «…\n[отменено]»
    /// (падение BackgroundToolAsyncTests под параллельной нагрузкой).
    package var outputSettled: Bool = false

    /// Исходный захват: итог для завершённой команды, накопленный вывод — для идущей.
    /// Панель и копирование вывода используют `displayOutput`.
    package var visibleOutput: String { isCompleted ? output : liveOutput + output }

    /// Команда для отображения. Исходная строка исполнения не меняется.
    package var displayCommand: String { SecretRedactor.redact(command) }

    /// Захват для отображения и копирования из панели, без известных секретов.
    package var displayOutput: String { SecretRedactor.redact(visibleOutput) }

    package init(id: String = UUID().uuidString,
         command: String,
         workingDirectory: String,
         createdAt: Date = Date(),
         sessionID: String? = nil) {
        self.id = id
        self.command = command
        self.workingDirectory = workingDirectory
        self.createdAt = createdAt
        self.sessionID = sessionID
    }

    package var isCompleted: Bool { exitCode != nil }

    /// Короткий заголовок для сайдбара и списка задач. Маскируется до сокращения.
    package var displayTitle: String {
        let masked = displayCommand
        let firstLine = masked
            .split(separator: "\n", omittingEmptySubsequences: false)
            .first.map(String.init) ?? masked
        return firstLine.count > 44 ? String(firstLine.prefix(44)) + "…" : firstLine
    }
}

/// Чистая логика фонового терминала: форматирование и сортировка.
package enum BackgroundCommandLogic {

    /// The right panel keeps only the newest commands — the list must not grow
    /// without bound over a long session (user directive 2026-11-13).
    package static let maxVisibleTasks = 10

    /// Предел текста результата команды для модели. Центр хранит до 1 МБ
    /// вывода; целиком это ~250 тыс. токенов на один вызов (T10, ревью
    /// 2026-12-13), что переполняет контекст хода.
    package static let maxResultChars = 40_000

    /// Сколько символов начала вывода сохранять при обрезке; остальное
    /// бюджета уходит на хвост — там обычно ошибки и итог сборки/тестов.
    package static let resultHeadChars = 8_000

    /// - Input: вывод процесса и код возврата.
    /// - Output: текст результата для карточки/инъекции.
    /// - What: добавляет код возврата к выводу (пустой вывод помечается);
    ///   длинный вывод обрезает до начала и хвоста с пометкой (T10).
    /// - Dependencies: `SecretRedactor`, `boundedOutput`.
    package static func renderResult(output: String, exitCode: Int) -> String {
        // Mask before cropping so neither edge can keep part of a known key.
        // This formats the model/timeline result; the terminal capture is unchanged.
        var text = output.isEmpty ? "(нет вывода)" : boundedOutput(SecretRedactor.redact(output))
        text += "\n(exit \(exitCode))"
        return text
    }

    /// - Input: полный вывод команды.
    /// - Output: вывод не длиннее `maxResultChars` (+ строка пометки).
    /// - What: оставляет первые `resultHeadChars` и последние символы,
    ///   между ними — сколько пропущено и как сузить вывод.
    /// - Dependencies: нет.
    package static func boundedOutput(_ output: String) -> String {
        guard output.count > maxResultChars else { return output }
        let tailChars = maxResultChars - resultHeadChars
        let omitted = output.count - maxResultChars
        return String(output.prefix(resultHeadChars))
            + "\n\n[… output truncated: \(omitted) chars omitted from the middle. "
            + "Narrow the command (grep, head, tail) to see the omitted part …]\n\n"
            + String(output.suffix(tailChars))
    }

    /// Долгоживущие процессы: серверы, вотчеры, `tail -f`. Сами они не
    /// завершаются, их вывод не решает следующий шаг — синхронный запуск
    /// просто подвешивает ход до таймаута центра (10 минут).
    private static let longLivedPatterns: [String] = [
        #"(?:^|[;&|]\s*)(?:npm|pnpm|yarn|bun)(?:\s+run)?\s+(?:dev|start|serve|watch)\b"#,
        #"(?:^|[;&|]\s*)(?:npx\s+|bunx\s+)?vite(?:\s+(?:dev|serve|preview))?(?:\s+-|\s*$)"#,
        #"\b(?:webpack|next|astro|nuxt)\s+(?:dev|serve|start)\b"#,
        #"\bwebpack-dev-server\b"#,
        #"\bng\s+serve\b"#,
        #"http\.server"#,
        #"(?:^|[;&|]\s*)(?:npx\s+|bunx\s+)?serve\b"#,
        #"\b(?:php\s+artisan\s+serve|rails\s+s(?:erver)?|flask\s+run|uvicorn|gunicorn)\b"#,
        #"\bmanage\.py\s+runserver\b"#,
        #"\bphp\s+-S\b"#,
        #"\btail\b[^|;&]*\s-[a-z]*f\b"#,
        #"(?:^|[;&|]\s*)watch\b"#,
        #"\bnodemon\b"#,
        #"\bentr\b"#,
        #"\b(?:tsc|cargo)\s+(?:-w|--watch|watch)\b"#,
        #"\bswift\s+run\b"#
    ]

    /// Долгоживущий ли процесс (сервер/вотчер) — его нельзя ждать синхронно.
    ///
    /// - Input: shell-команда из вызова run_command.
    /// - Output: true для серверов, вотчеров и `tail -f`.
    /// - What: F4 (owner 2026-12-12, «фон — только когда мешает доделке и
    ///   не влияет на последовательность»). Такие команды уходят в фон
    ///   ВСЕГДА, даже без `background=true`.
    /// - Dependencies: нет (чистая функция по регулярным выражениям).
    package static func isLongLived(command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let range = NSRange(location: 0, length: (trimmed as NSString).length)
        return longLivedPatterns.contains { pattern in
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))?
                .firstMatch(in: trimmed, range: range) != nil
        }
    }

    /// Достойна ли команда фонового запуска.
    ///
    /// - Input: shell-команда из вызова run_command.
    /// - Output: true только для долгоживущих процессов.
    /// - What: F4 — как в opencode, сборки и тесты (`swift build`,
    ///   `xcodebuild`, `make`, `npm run build`, `cargo test`) идут
    ///   синхронно даже при `background=true`: следующий шаг зависит от их
    ///   итога, фон ломал последовательность (модель шла дальше, а ошибки
    ///   сборки приходили потом отдельной инъекцией).
    /// - Dependencies: `isLongLived`.
    package static func isBackgroundWorthy(command: String) -> Bool {
        isLongLived(command: command)
    }

    /// Нужно ли сообщить модели и в ленту о завершившейся задаче.
    ///
    /// - Input: задача и id уже показанных.
    /// - Output: true только для завершённой, ещё не показанной задачи,
    ///   которая не вернулась синхронным ответом run_command.
    /// - What: единое правило для инъекции между итерациями и финальной.
    /// - Dependencies: нет.
    package static func needsCompletionReport(_ task: BackgroundCommandTask, reported: Set<String>) -> Bool {
        // outputSettled: завершение без подмешанного вывода давало пустой
        // «Результат недоступен» в карточке (гонка cancel/complete, 14.12).
        task.isCompleted && task.outputSettled && !task.deliveredInline && !reported.contains(task.id)
    }

    /// Grace синхронного run_command: не уложилась — процесс уходит в фон
    /// (не убивается), итог придёт фоновой инъекцией (owner 14.12).
    package static let syncGraceSeconds: TimeInterval = 120

    /// Команда сама уводит процесс в фон shell-синтаксисом: строка
    /// заканчивается на одиночный `&` (сервер с `&` в конце строки).
    ///
    /// - Input: текст команды.
    /// - Output: true при shell-фоне в любой строке команды.
    /// - What: построчная проверка хвоста `&` (не `&&`); кавычки не парсятся —
    ///   эвристика для решения хоста, а не полноценный shell-парсер.
    /// - Dependencies: нет.
    package static func isShellBackgrounded(command: String) -> Bool {
        for line in command.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix("&") && !trimmed.hasSuffix("&&") { return true }
        }
        return false
    }

    /// Секция «Фоновые терминалы» для точечного контекста: работающие
    /// задачи сессии с командами и временем работы (owner 14.12).
    ///
    /// - Input: задачи центра и текущий момент.
    /// - Output: тело секции или nil, если работающих нет.
    /// - What: новые сверху, не больше 10, команда в одну строку (≤80 симв.).
    /// - Dependencies: `BackgroundCommandTask.displayCommand`.
    package static func runningTerminalsSection(tasks: [BackgroundCommandTask],
                                        now: Date = Date()) -> String? {
        let running = tasks
            .filter { !$0.isCompleted }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(10)
        guard !running.isEmpty else { return nil }
        return running.map { task in
            let seconds = max(0, Int(now.timeIntervalSince(task.createdAt)))
            let elapsed = seconds < 60 ? "\(seconds) с" : "\(seconds / 60) мин"
            let flat = task.displayCommand
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            let short = flat.count > 80 ? String(flat.prefix(80)) + "…" : flat
            return "- id=\(String(task.id.prefix(8))) · \(short) · работает \(elapsed)"
        }.joined(separator: "\n")
    }

    /// Имя tool-части завершившейся фоновой задачи. Отличается от
    /// `run_command`, чтобы пассивный отчёт не сливался в один спойлер с ещё
    /// выполняющимися вызовами: вывод фона обязан быть закрыт по умолчанию
    /// (owner directive 2026-12-12).
    package static let completionToolName = "background_result"

    /// Является ли имя инструмента пассивным отчётом фоновой задачи.
    ///
    /// - Input: имя tool-части.
    /// - Output: true для `completionToolName`.
    /// - What: сегментация отделяет такие части от активных групп вызовов.
    /// - Dependencies: нет.
    package static func isCompletionToolName(_ name: String) -> Bool {
        name == completionToolName
    }

    /// Часть таймлайна для завершившейся фоновой задачи: вызов инструмента
    /// (спойлер инспектора), а не текстовая простыня в чате.
    ///
    /// - Input: завершённая задача центра.
    /// - Output: `.toolCall` с командой в аргументах и результатом.
    /// - What: сохраняет только отображаемую команду для спойлера и истории;
    ///   исходная команда остаётся в задаче для явного копирования из терминала.
    /// - Dependencies: `renderResult`, `BackgroundCommandTask.displayCommand`.
    package static func completionPart(for task: BackgroundCommandTask) -> MessagePartContent {
        let rendered = renderResult(output: task.output, exitCode: task.exitCode ?? -1)
        let object: [String: Any] = ["command": task.displayCommand, "background": "true"]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        let args = String(data: data, encoding: .utf8) ?? #"{"background":"true","command":""}"#
        return .toolCall(name: completionToolName, args: args, result: rendered, callID: task.id)
    }

    /// Активные задачи — новые сверху.
    /// - Input: `tasks` — [BackgroundCommandTask]
    /// - Output: [BackgroundCommandTask]
    /// - What: Активные задачи — новые сверху.
    /// - Dependencies: `BackgroundCommandTask`
    package static func sortedActive(_ tasks: [BackgroundCommandTask]) -> [BackgroundCommandTask] {
        tasks.sorted { $0.createdAt > $1.createdAt }
    }

    /// Завершённые задачи — новые сверху.
    /// - Input: `tasks` — [BackgroundCommandTask]
    /// - Output: [BackgroundCommandTask]
    /// - What: Завершённые задачи — новые сверху.
    /// - Dependencies: `BackgroundCommandTask`
    package static func sortedFinished(_ tasks: [BackgroundCommandTask]) -> [BackgroundCommandTask] {
        tasks.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
    }

    /// Только активные команды одного чата — новые сверху, не больше
    /// `limit`. Правая панель «Терминал» показывает ровно этот список:
    /// завершённые задания там не висят (owner 2026-12-13). Чат не открыт —
    /// список пуст.
    /// - Input: все задачи центра, id открытого чата, лимит строк.
    /// - Output: активные задачи этого чата, новые сверху.
    /// - What: фильтр по чату и незавершённости плюс сортировка и лимит.
    /// - Dependencies: `sortedActive`, `maxVisibleTasks`.
    package static func activeTasks(_ tasks: [BackgroundCommandTask],
                            sessionID: String?,
                            limit: Int = maxVisibleTasks) -> [BackgroundCommandTask] {
        guard let sessionID, !sessionID.isEmpty else { return [] }
        let mine = tasks.filter { $0.sessionID == sessionID && !$0.isCompleted }
        return Array(sortedActive(mine).prefix(max(0, limit)))
    }

    /// Commands visible in one chat's terminal: strictly that chat's tasks,
    /// active first, newest first, capped at `limit`. Without an open chat the
    /// list is empty — a command never floats into another chat's panel.
    /// - Input: `tasks` — [BackgroundCommandTask], `sessionID` — String?, `limit` — Int
    /// - Output: [BackgroundCommandTask]
    /// - What: Commands visible in one chat's terminal: strictly that chat's tasks, active first, newest first, capped at `limit`. Without an open chat the list is empty — a command never floats into another chat's panel.
    /// - Dependencies: `BackgroundCommandTask`
    package static func visibleTasks(_ tasks: [BackgroundCommandTask],
                             sessionID: String?,
                             limit: Int = maxVisibleTasks) -> [BackgroundCommandTask] {
        guard let sessionID, !sessionID.isEmpty else { return [] }
        let mine = tasks.filter { $0.sessionID == sessionID }
        let active = sortedActive(mine.filter { !$0.isCompleted })
        let finished = sortedFinished(mine.filter(\.isCompleted))
        return Array((active + finished).prefix(max(0, limit)))
    }
}
