import Foundation
import MyCoderCore

/// Краткая сводка файлов для вердикта диспетчера директив (orchestrator
/// intake). Раньше перед вердиктом собирался полный точечный контекст
/// обычного хода: он помечал чат как «собирается контекст» и не снимал
/// метку (отправка молча блокировалась), писал шаги в панель идущего хода,
/// сохранял память и журнал задачи, гонял внутреннюю модель-планировщик и
/// анализ влияния — ради трёх строк сводки, после чего пакет выбрасывался.
/// Диспетчеру нужно одно: какие файлы директива, скорее всего, заденет,
/// чтобы сравнить их с файлами идущего хода. Это детерминированный ранжир
/// по индексу — без модели, без UI, без записи состояния.
///
/// - Input: доска индекса проекта и текст директивы.
/// - Output: строки «путь (символы)» или nil, когда совпадений нет.
/// - Dependencies: `CandidateRanker`.
package enum IntakeContextSummaryLogic {

    /// Столько файлов диспетчеру достаточно для решения о пересечении.
    package static let maxFiles = 8
    /// Символов на файл — ровно чтобы опознать место, не больше.
    package static let maxSymbolsPerFile = 3

    /// - Input: `board` — доска индекса; `query` — текст директивы.
    /// - Output: многострочная сводка или nil.
    /// - What: ранжирует файлы так же, как точечный контекст обычного хода,
    ///   и печатает путь с первыми совпавшими символами и их строками.
    /// - Dependencies: `CandidateRanker.rank`.
    package static func summary(board: ContextBoard, query: String) -> String? {
        let candidates = CandidateRanker.rank(
            board: board,
            query: query,
            limit: maxFiles,
            budgetBytes: Int.max
        )
        guard !candidates.isEmpty else { return nil }
        let lines = candidates.map { candidate -> String in
            var seen = Set<String>()
            let symbols = candidate.matchedSymbols
                .filter { seen.insert($0.name).inserted }
                .prefix(maxSymbolsPerFile)
                .map { "\($0.name):\($0.line)" }
            guard !symbols.isEmpty else { return "  \(candidate.path)" }
            return "  \(candidate.path) (\(symbols.joined(separator: ", ")))"
        }
        return (["likely files (index ranking):"] + lines).joined(separator: "\n")
    }
}
