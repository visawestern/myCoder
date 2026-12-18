import Foundation

import MyCoderCore
import MyCoderStorage

/// Итоги стадий сборки контекста для журнала: текст и статус каждой стадии
/// строятся из настоящих результатов конвейера. Вынесено из
/// ContextAssemblyLogLogic.swift ради лимита файла (600 строк).
extension ContextAssemblyLogLogic {

    /// - Input: результат локального планировщика или nil.
    /// - Output: текст трассы плана и статус; без результата — предупреждение о
    ///   детерминированном плане.
    /// - What: запасной план тоже помечается предупреждением.
    /// - Dependencies: `TurnContextCompiler.planTraceText`.
    package static func planningResult(_ result: LocalQueryPlanResult?) -> (String, Status) {
        guard let result else {
            return ("Локальный планировщик не вернул результата — использован детерминированный план.", .warning)
        }
        switch result.status {
        case .local:
            return (TurnContextCompiler.planTraceText(result), .done)
        case .fallback:
            return (TurnContextCompiler.planTraceText(result), .warning)
        }
    }

    /// - Input: секции пакета.
    /// - Output: список скиллов и инструкций проекта и статус; без них — предупреждение.
    /// - What: инструкции проекта (AGENTS.md и др.) показываются той же стадией.
    /// - Dependencies: нет.
    package static func skillsResult(sections: [ContextSection]) -> (String, Status) {
        let skills = sections.filter { $0.title.hasPrefix("Скилл:") }
        // Инструкции проекта (AGENTS.md и др.) идут той же стадией, но
        // отдельной секцией «Инструкции проекта (файл)» — лог обязан их
        // видеть, иначе стадия выглядит пустой при полных правилах в пакете.
        let rules = sections.first { $0.title.hasPrefix("Инструкции проекта") }
        guard !skills.isEmpty || rules != nil else {
            return ("Подходящих скиллов нет — секция не добавлена.", .warning)
        }
        var lines: [String] = []
        if !skills.isEmpty {
            let names = skills.map { String($0.title.dropFirst("Скилл: ".count)) }
            lines.append("Скиллов: \(skills.count)")
            lines.append(contentsOf: names.map { "- \($0)" })
        }
        if let rules {
            lines.append("Инструкции проекта: \(rules.title) (\(rules.body.utf8.count) Б)")
        }
        return (lines.joined(separator: "\n"), .done)
    }

    /// Итог шага «Состояние задачи».
    ///
    /// - Input: текст состояния (nil — не найдено) и признак первого хода.
    /// - Output: текст и статус шага.
    /// - What: F5 — пустое состояние на первом ходе чата — норма (done);
    ///   пустое на продолжении — предупреждение.
    /// - Dependencies: нет.
    package static func ledgerResult(summary: String?, isFirstTurn: Bool) -> (String, Status) {
        if let summary, !summary.isEmpty {
            return ("Состояние задачи: \(summary.count) символов.", .done)
        }
        if isFirstTurn {
            return ("Первый ход чата: состояние задачи начнёт копиться с ответов.", .done)
        }
        return (summary == nil ? "Состояние задачи не найдено." : "Состояние задачи пустое.", .warning)
    }

    /// Итог стадии «Граф кода» для панели шагов.
    ///
    /// - Input: секции пакета и пробелы контекста (`pack.unknowns`).
    /// - Output: текст и статус шага.
    /// - What: F3 — при сбое графа показывает настоящую ошибку
    ///   («граф кода недоступен: …») статусом failed, а не общую фразу
    ///   «индекс пуст или стадия не запускалась».
    /// - Dependencies: нет.
    package static func graphResult(sections: [ContextSection], unknowns: [String] = []) -> (String, Status) {
        guard let graph = sections.first(where: { $0.title == ContextSection.codeGraphTitle }) else {
            if let failure = unknowns.first(where: { $0.hasPrefix("граф кода недоступен") }) {
                return ("Граф кода не собран: \(failure)", .failed)
            }
            if let trimmed = unknowns.first(where: { $0.lowercased().contains("граф") }) {
                return ("Секция графа не вошла в пакет: \(trimmed)", .warning)
            }
            return ("Секция графа не добавлена: индекс пуст или стадия не запускалась.", .warning)
        }
        if graph.body.contains("нет символов, подходящих под запрос") {
            return ("Символов по запросу не найдено — граф пуст.", .warning)
        }
        return (graph.body, .done)
    }

    /// - Input: манифест файлов пакета и пробелы контекста.
    /// - Output: проверенные, включённые и отброшенные файлы с пробелами и статус.
    /// - What: предупреждение только при пустом пакете или настоящих потерях;
    ///   выброшенные дубликаты потерей не считаются.
    /// - Dependencies: `ContextDeduplication.isDuplicateDrop`.
    package static func filesResult(manifest: ContextManifest, unknowns: [String]) -> (String, Status) {
        var lines: [String] = ["Кандидатов проверено: \(manifest.considered)"]
        if manifest.included.isEmpty {
            lines.append("В пакет не попал ни один файл.")
        } else {
            lines.append("Файлов в пакете: \(manifest.included.count)")
            lines.append(contentsOf: manifest.included.map { "- \($0)" })
        }
        if !manifest.dropped.isEmpty {
            lines.append("Отброшено: \(manifest.dropped.count)")
            lines.append(contentsOf: manifest.dropped.map { "- \($0.path) — \($0.reason)" })
        }
        if !unknowns.isEmpty {
            lines.append("Пробелы в контексте:")
            lines.append(contentsOf: unknowns.map { "- \($0)" })
        }
        // Повтор, выброшенный дедупликацией, ничего не теряет — это не
        // предупреждение; предупреждают только настоящие потери.
        let realDrops = manifest.dropped.filter { !ContextDeduplication.isDuplicateDrop($0) }
        let status: Status = manifest.included.isEmpty || !realDrops.isEmpty ? .warning : .done
        return (lines.joined(separator: "\n"), status)
    }

    /// - Input: отчёт о связях или nil и признак истёкшего бюджета.
    /// - Output: признаки изменения, счётчики и список зависимостей и статус.
    /// - What: пустой отчёт — предупреждение: он не доказывает, что связей нет.
    /// - Dependencies: нет.
    package static func impactResult(_ impact: ImpactReport?, timedOut: Bool) -> (String, Status) {
        if timedOut {
            return ("Бюджет анализа связей истёк — продолжил без отчёта о зависимостях.", .warning)
        }
        guard let impact else {
            return ("Отчёт о связях не построен.", .warning)
        }
        if impact.isEmpty {
            return ("Подтверждённых связей нет. Это не доказывает отсутствие зависимостей.", .warning)
        }
        var lines: [String] = []
        if !impact.triggers.isEmpty {
            lines.append("Признаки изменения: \(impact.triggers.joined(separator: ", "))")
        }
        lines.append("Кандидатов ядра: \(impact.affected.count)")
        lines.append("Зависимостей: \(impact.dependents.count)")
        lines.append("Решений по связям: \(impact.fates.count)")
        lines.append("Вопросов: \(impact.questions.count)")
        for dependency in impact.dependents {
            let location = dependency.startLine.map { ":\($0)" } ?? ""
            lines.append("- \(dependency.kind) \(dependency.name) — \(dependency.path)\(location) [\(dependency.edge.rawValue)]")
        }
        return (lines.joined(separator: "\n"), .done)
    }

    /// - Input: итог подготовки контекста к отправке.
    /// - Output: состав пакета (секции, файлы, память, токены, размер) и статус.
    /// - What: без пакета статус следует из причины (выключено, без проекта, сбой).
    /// - Dependencies: `SendContextPreparationLogic.summary`.
    package static func packResult(_ preparation: SendContextPreparation) -> (String, Status) {
        guard let pack = preparation.pack else {
            let status: Status
            switch preparation.status {
            case .failed: status = .failed
            case .disabled, .projectless, .projectlessFirstTurn: status = .skipped
            default: status = .warning
            }
            return (SendContextPreparationLogic.summary(preparation), status)
        }
        var lines: [String] = []
        lines.append("Секций: \(pack.sections.count)")
        lines.append("Файлов: \(pack.manifest.included.count)")
        lines.append("Память: \(pack.memoryIDs.count)")
        lines.append("Цитат: \(pack.citations.count)")
        lines.append("Оценка: \(pack.estimatedTokens) токенов")
        lines.append("Полный payload: \(pack.auditText.utf8.count) Б")
        if let ledger = pack.ledgerSummary, !ledger.isEmpty {
            lines.append("Состояние задачи: есть")
        }
        if !pack.unknowns.isEmpty {
            lines.append("Пробелы: \(pack.unknowns.count)")
        }
        if let warning = preparation.warning, !warning.isEmpty {
            lines.append("Предупреждение: \(warning)")
        }
        let status: Status
        switch preparation.status {
        case .compiled, .chatContext: status = .done
        case .failed: status = .failed
        case .disabled, .projectless, .projectlessFirstTurn: status = .skipped
        case .noEvidence: status = .warning
        }
        return (lines.joined(separator: "\n"), status)
    }
}
