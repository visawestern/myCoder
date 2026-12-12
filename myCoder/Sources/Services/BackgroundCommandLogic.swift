import Foundation

/// Состояние одной фоновой команды (терминал).
struct BackgroundCommandTask: Identifiable, Equatable, Sendable {
    enum State: String, Sendable {
        case running
        case completed
        case terminated
    }

    let id: String
    let command: String
    let workingDirectory: String
    /// Chat that started the command. The right-panel terminal shows only the
    /// commands of the open chat (user directive 2026-11-13); nil is kept for
    /// legacy callers that do not belong to a chat.
    let sessionID: String?
    let createdAt: Date
    var state: State = .running
    var output: String = ""
    var exitCode: Int?
    var finishedAt: Date?

    init(id: String = UUID().uuidString,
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

    var isCompleted: Bool { exitCode != nil }

    /// Короткий заголовок для сайдбара (первая строка команды).
    var displayTitle: String {
        let firstLine = command
            .split(separator: "\n", omittingEmptySubsequences: false)
            .first.map(String.init) ?? command
        return firstLine.count > 44 ? String(firstLine.prefix(44)) + "…" : firstLine
    }
}

/// Чистая логика фонового терминала: форматирование и сортировка.
enum BackgroundCommandLogic {

    /// The right panel keeps only the newest commands — the list must not grow
    /// without bound over a long session (user directive 2026-11-13).
    static let maxVisibleTasks = 10

    static func renderResult(output: String, exitCode: Int) -> String {
        var text = output.isEmpty ? "(нет вывода)" : output
        text += "\n(exit \(exitCode))"
        return text
    }

    /// Команды, которым фон разрешён: долгоживущие серверы/вотчеры и
    /// длинные сборки. Короткие команды (echo/wc/ls/…) фоном не запускаются:
    /// их результат приходит сразу и не засоряет чат инъекциями.
    private static let backgroundWorthyPatterns: [String] = [
        #"(?:^|[;&|]\s*)(?:npm|pnpm|yarn|bun)(?:\s+run)?\s+dev\b"#,
        #"(?:^|[;&|]\s*)(?:npx\s+|bunx\s+)?vite(?:\s|$)"#,
        #"\b(?:webpack|next|astro)\s+(?:dev|serve)\b"#,
        #"\bng\s+serve\b"#,
        #"http\.server"#,
        #"(?:^|[;&|]\s*)(?:npx\s+|bunx\s+)?serve\b"#,
        #"\btail\b[^|;&]*\s-[a-z]*f\b"#,
        #"(?:^|[;&|]\s*)watch\b"#,
        #"\bnodemon\b"#,
        #"\bentr\b"#,
        #"\bxcodebuild\b"#,
        #"\bswift\s+build\b"#,
        #"\bcargo\s+(?:build|test)\b"#,
        #"\bgo\s+build\b"#,
        #"\b(?:npm|pnpm|yarn|bun)(?:\s+run)?\s+build\b"#,
        #"\bnext\s+build\b"#,
        #"(?:^|[;&|]\s*)make\b"#
    ]

    /// Достойна ли команда фонового запуска (сервер/вотчер/длинная сборка).
    ///
    /// - Input: shell-команда из вызова run_command.
    /// - Output: true только для долгоживущих процессов и длинных сборок.
    /// - What: фон — в определенных случаях (owner 2026-12-12); короткое
    ///   выполняется синхронно и не плодит инъекций в чат по завершении.
    /// - Dependencies: нет (чистая функция по регуляркам).
    static func isBackgroundWorthy(command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let range = NSRange(location: 0, length: (trimmed as NSString).length)
        return backgroundWorthyPatterns.contains { pattern in
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))?
                .firstMatch(in: trimmed, range: range) != nil
        }
    }

    /// Имя tool-части завершившейся фоновой задачи. Отличается от
    /// `run_command`, чтобы пассивный отчёт не сливался в один спойлер с ещё
    /// выполняющимися вызовами: вывод фона обязан быть закрыт по умолчанию
    /// (owner directive 2026-12-12).
    static let completionToolName = "background_result"

    /// Является ли имя инструмента пассивным отчётом фоновой задачи.
    ///
    /// - Input: имя tool-части.
    /// - Output: true для `completionToolName`.
    /// - What: сегментация отделяет такие части от активных групп вызовов.
    /// - Dependencies: нет.
    static func isCompletionToolName(_ name: String) -> Bool {
        name == completionToolName
    }

    /// Часть таймлайна для завершившейся фоновой задачи: вызов инструмента
    /// (спойлер инспектора), а не текстовая простыня в чате.
    ///
    /// - Input: завершённая задача центра.
    /// - Output: `.toolCall` с командой в аргументах и результатом.
    /// - What: вывод фона пользователь открывает сам в закрытом по умолчанию
    ///   спойлере; в ленту инъекции идёт только компактная строка завершения.
    /// - Dependencies: `renderResult`.
    static func completionPart(for task: BackgroundCommandTask) -> MessagePartContent {
        let rendered = renderResult(output: task.output, exitCode: task.exitCode ?? -1)
        let object: [String: Any] = ["command": task.command, "background": "true"]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        let args = String(data: data, encoding: .utf8) ?? #"{"background":"true","command":""}"#
        return .toolCall(name: completionToolName, args: args, result: rendered, callID: task.id)
    }

    /// Активные задачи — новые сверху.
    static func sortedActive(_ tasks: [BackgroundCommandTask]) -> [BackgroundCommandTask] {
        tasks.sorted { $0.createdAt > $1.createdAt }
    }

    /// Завершённые задачи — новые сверху.
    static func sortedFinished(_ tasks: [BackgroundCommandTask]) -> [BackgroundCommandTask] {
        tasks.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
    }

    /// Commands visible in one chat's terminal: strictly that chat's tasks,
    /// active first, newest first, capped at `limit`. Without an open chat the
    /// list is empty — a command never floats into another chat's panel.
    static func visibleTasks(_ tasks: [BackgroundCommandTask],
                             sessionID: String?,
                             limit: Int = maxVisibleTasks) -> [BackgroundCommandTask] {
        guard let sessionID, !sessionID.isEmpty else { return [] }
        let mine = tasks.filter { $0.sessionID == sessionID }
        let active = sortedActive(mine.filter { !$0.isCompleted })
        let finished = sortedFinished(mine.filter(\.isCompleted))
        return Array((active + finished).prefix(max(0, limit)))
    }
}
