import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure formatting shared by the stored inspection snapshot and message UI.
package enum TurnPresentation {
    /// - Input: массив событий или nil; fallback.
    /// - Output: события через пустую строку или fallback.
    /// - What: маскирует диагностический текст перед показом и копированием.
    /// - Dependencies: RawDiagnosticRedaction.
    package static func rawText(events: [String]?, fallback: String) -> String {
        guard let events, !events.isEmpty else { return RawDiagnosticRedaction.redact(fallback) }
        return events.map(RawDiagnosticRedaction.redact).joined(separator: "\n\n")
    }

    /// - Input: system, context, request.
    /// - Output: склеенный промпт с тремя секциями.
    /// - What: форматирует секции системной инструкции, контекста и запроса.
    /// - Dependencies: нет.
    package static func payload(system: String, context: String, request: String) -> String {
        "## Системная инструкция\n\(system)\n\n## Точечный контекст\n\(context)\n\n## Запрос пользователя\n\(request)"
    }

    /// Stable groups keep the tab bar usable when a turn includes many files.
    /// - Input: `text` — String
    /// - Output: [ContextSection]
    /// - What: Stable groups keep the tab bar usable when a turn includes many files.
    /// - Dependencies: `ContextSection`, `ContextSection.codeGraphTitle`, `ContextSection.impactTitle`
    package static func inspectionTabs(_ text: String) -> [ContextSection] {
        var groups: [String: [String]] = [:]
        for section in sections(text) {
            let group: String
            let key = ContextPromptLabels.key(section.title)
            switch key {
            case "Системная инструкция": group = "Инструкции"
            case "План запроса", "Состояние задачи", "Вопросы внутренней модели", "Инструкции задачи": group = "Задача"
            case "История чата": group = "Диалог"
            case "Память проекта": group = "Память"
            case ContextSection.codeGraphTitle, ContextSection.impactTitle: group = "Связи"
            case "Пробелы", "Не вошло": group = "Пробелы"
            case "Запрос", "Запрос пользователя": group = "Запрос"
            case "Контекст", "Точечный контекст": group = "Контекст"
            default:
                if key.hasPrefix("Инструкции проекта") { group = "Инструкции" }
                else if key.hasPrefix("Скилл:") { group = "Навыки" }
                else { group = "Файлы" }
            }
            groups[group, default: []].append("## \(section.title)\n\(section.body)")
        }
        let order: [String] = ["Инструкции", "Задача", "Диалог", "Память", "Навыки", "Связи", "Файлы", "Пробелы", "Контекст", "Запрос"]
        let grouped = order.compactMap { title -> ContextSection? in
            guard let bodies = groups[title] else { return nil }
            return ContextSection(title: title, body: bodies.joined(separator: "\n\n"))
        }
        // User directive 2026-11-08: the FIRST tab of the context dialog is the
        // "Итоговый промпт" — the full real prompt sent to the model. It is
        // prepended so the dialog opens on it by default.
        return [ContextSection(title: "Итоговый промпт", body: text)] + grouped
    }

    /// - Input: текст с markdown-заголовками.
    /// - Output: секции с заголовками и телом.
    /// - What: идёт по строкам, копит тело и сбрасывает по заголовку.
    /// - Dependencies: `flush`, `ContextSection`.
    package static func sections(_ text: String) -> [ContextSection] {
        var result: [ContextSection] = []
        var title = "Контекст"
        var lines: [String] = []
        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет непустую секцию из накопленных строк.
        /// - Dependencies: `title`, `lines`, `result`.
        func flush() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { result.append(ContextSection(title: title, body: body)) }
        }
        var fence: String?
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(while: { $0 == trimmed.first }))
                if fence == nil { fence = marker }
                else if marker == fence { fence = nil }
                lines.append(line)
                continue
            }
            if fence == nil, line.hasPrefix("## ") {
                flush()
                title = String(line.dropFirst(3))
                lines = []
            } else { lines.append(line) }
        }
        flush()
        return result
    }
}

/// Uses only models explicitly assigned to internal work, with validated pointers.
///
/// Ждём модель без таймаута. Сетевые ошибки повторяем до отмены хода.
package enum InternalContextPlanner {
    package static let assignedModelCompletion: @Sendable ([DirectChatMessage], TimeInterval?) async throws -> String = {
        messages, timeout in
        try await InternalModelRunner.complete(messages: messages, timeout: timeout)
    }

    /// - Input: сообщение, контекст, параметры ожидания, внутренняя модель и
    ///   необязательное переопределение маршрута.
    /// - Output: результат локального плана.
    /// - What: строит промпт планировщика, зовёт модель и разбирает план.
    /// - Dependencies: `LocalPlannerPromptBuilder`, `LocalQueryPlanParser`, `LocalPlannerContext`.
    package static func plan(message: String, context: LocalPlannerContext,
                     retries: InternalReviewRetries = InternalReviewRetries(),
                     defaultComplete: @Sendable ([DirectChatMessage], TimeInterval?) async throws -> String = assignedModelCompletion,
                     complete: (@Sendable ([DirectChatMessage]) async throws -> String)? = nil) async -> LocalQueryPlanResult {
        let prompt = LocalPlannerPromptBuilder.build(message: message, context: context)
        let messages = [
            DirectChatMessage(role: "system", content: prompt.system),
            DirectChatMessage(role: "user", content: prompt.user)
        ]
        do {
            let response: String? = try await RequestRetryPolicy.withRetries(
                retryNow: retries.retryNow, sleep: retries.sleep, onStatus: retries.onStatus
            ) {
                do {
                    if let complete { return try await complete(messages) }
                    // No total per-call deadline; transport silence handling still applies.
                    return try await defaultComplete(messages, nil)
                } catch is InternalModelRunner.NoModelError { return nil }
                catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            }
            try Task.checkCancellation()
            guard let raw = response else { throw InternalModelRunner.NoModelError() }
            let parsed = try LocalQueryPlanParser.parseDetailed(raw)
            let resolved = LocalQueryPlanParser.resolve(parsed.plan, context: context)
            // Незнакомые имена модулей — промахи классификации: в протокол хода.
            let dropped = resolved.dropped + parsed.unknownModules.map { "module:\($0)" }
            guard !resolved.plan.isEmpty else {
                return .init(plan: nil, status: .fallback(reason: "empty internal plan"), dropped: dropped)
            }
            return .init(plan: resolved.plan, status: .local(model: "внутренняя модель"), dropped: dropped)
        } catch is InternalModelRunner.NoModelError {
            // Named explicitly: "no internal model assigned" is a setup fact
            // the user can fix, not a transport failure to guess about.
            return .init(plan: nil, status: .fallback(reason: "внутренняя модель не назначена"), dropped: [])
        } catch {
            return .init(plan: nil, status: .fallback(reason: error.localizedDescription), dropped: [])
        }
    }
}
