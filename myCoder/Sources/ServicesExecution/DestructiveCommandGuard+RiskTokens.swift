import Foundation

extension DestructiveCommandGuard {

    // MARK: - Helpers

    /// Lowercased arguments joined by spaces.
    ///
    /// Вход: аргументы. Выход: нормализованная строка. Зависимости: нет.
    /// - What: lowercase-аргументы, склеенные пробелом.
    private static func joined(_ args: [String]) -> String {
        args.map { $0.lowercased() }.joined(separator: " ")
    }

    /// First non-flag argument — the verb of tools like kubectl/helm/flyway.
    ///
    /// Вход: аргументы. Выход: глагол или nil. Зависимости: нет.
    /// - What: первый не-флаговый аргумент.
    private static func verb(_ args: [String]) -> String? {
        args.first { !$0.hasPrefix("-") }?.lowercased()
    }

    /// First token that looks like a database file (`.db`, `.sqlite`, …).
    ///
    /// Вход: токены команды. Выход: путь или nil. Зависимости: нет.
    /// - What: первый токен, похожий на файл БД.
    private static func databaseFileToken(in tokens: [String]) -> String? {
        let suffixes = [".db", ".sqlite", ".sqlite3", ".dump", ".sql"]
        return tokens.first { token in
            let lower = token.lowercased()
            return suffixes.contains { lower.hasSuffix($0) }
        }
    }
}
}
