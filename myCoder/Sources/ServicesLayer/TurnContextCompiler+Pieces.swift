import Foundation

import MyCoderCore
import MyCoderStorage
extension TurnContextCompiler {

    /// Когда точная ссылка не сработала (устаревший символ/строка,
    /// нестандартная кодировка), не теряем файл: читаем его целиком с
    /// пометкой причины (запрос 2026-11-13).
    /// - Input: `path` — String, `projectRoot` — String, `reason` — String
    /// - Output: String?
    /// - What: Когда точная ссылка не сработала (устаревший символ/строка, нестандартная кодировка), не теряем файл: читаем его целиком с пометкой причины (запрос 2026-11-13).
    /// - Dependencies: `ContextMaterializer.block`, `TaskReference`
    package static func fallbackBlock(path: String,
                              projectRoot: String,
                              reason: String, language: AppLanguage = .russian) -> String? {
        try? ContextMaterializer.block(
            for: TaskReference(path: path, symbol: nil,
                               startLine: nil, endLine: nil, why: nil),
            projectRoot: projectRoot,
            fallbackReason: reason, language: language
        )
    }

    /// Файл не больше этого размера уходит удалённой модели целиком: кусок
    /// в 60–80 строк из небольшого файла почти всегда заставлял её дочитывать
    /// тот же файл инструментом — лишний ход и лишние токены (оркестрация,
    /// 2026-12-15). ~12 КБ ≈ 3k токенов, в бюджет пака помещается с запасом.
    package static let wholeFileMaxBytes = 12 * 1024

    /// One block per file: the line the user pointed at, the whole file when
    /// it is small, or the most relevant symbol. Several overlapping blocks of
    /// the same file waste the budget and add nothing.
    /// - Input: `candidate` — ContextCandidate, `plan` — ContextQueryPlan
    /// - Output: TaskReference?
    /// - What: One block per file: the line the user pointed at, the whole file when it is small, or the most relevant symbol. Several overlapping blocks of the same file waste the budget and add nothing.
    /// - Dependencies: `ContextCandidate`, `ContextQueryPlan`, `TaskReference`
    package static func reference(for candidate: ContextCandidate,
                          plan: ContextQueryPlan) -> TaskReference? {
        if plan.files.contains(candidate.path), let line = plan.lineNumbers.first {
            return TaskReference(path: candidate.path, symbol: nil,
                                 startLine: max(1, line - 5),
                                 endLine: line + 25, why: nil)
        }
        if candidate.estimatedBytes > 0, candidate.estimatedBytes <= wholeFileMaxBytes {
            return TaskReference(path: candidate.path, symbol: nil,
                                 startLine: nil, endLine: nil, why: nil)
        }
        if let symbol = candidate.matchedSymbols.first {
            return TaskReference(path: candidate.path, symbol: symbol.name,
                                 startLine: nil, endLine: nil, why: nil)
        }
        return TaskReference(path: candidate.path, symbol: nil,
                             startLine: 1, endLine: nil, why: nil)
    }

    /// - Input: кандидат, корень проекта и проверка размера.
    /// - Output: причина устаревания записи индекса или nil.
    /// - What: размер на диске не совпадает с записанным (файл правили мимо
    ///   приложения) — точная ссылка на строки уже не доказательство (книга 1.6).
    /// - Dependencies: `fileSize`.
    package static func staleIndexReason(for candidate: ContextCandidate,
                                         projectRoot: String,
                                         fileSize: (String) -> Int?, language: AppLanguage = .russian) -> String? {
        guard candidate.estimatedBytes > 0 else { return nil }
        let path = candidate.path.hasPrefix("/")
            ? candidate.path
            : URL(fileURLWithPath: projectRoot).appendingPathComponent(candidate.path).path
        guard let size = fileSize(path), size != candidate.estimatedBytes else { return nil }
        if language != .russian { return "Stale index. Disk \(size) B, index \(candidate.estimatedBytes) B." }
        return "индекс устарел: на диске \(size) Б, в индексе \(candidate.estimatedBytes) Б"
    }

    /// - Input: `reference`; `block` — markdown-блок с заголовком `### path:start-end`.
    /// - Output: цитата с путём, строками и символом или nil, если заголовок не разобран.
    /// - What: парсит диапазон строк из первой строки блока.
    /// - Dependencies: `TaskReference`, `ContextCitation`.
    package static func citation(for reference: TaskReference, block: String) -> ContextCitation? {
        guard let header = block.split(separator: "\n").first else { return nil }
        // Header shape: `### path:start-end[ — symbol]`
        guard let colon = header.lastIndex(of: ":") else { return nil }
        let ranges = header[header.index(after: colon)...].split(separator: " ").first ?? ""
        let parts = ranges.split(separator: "-")
        guard parts.count == 2,
              let start = Int(parts[0]),
              let end = Int(parts[1]) else { return nil }
        return ContextCitation(path: reference.path, startLine: start, endLine: end, symbol: reference.symbol)
    }
}
