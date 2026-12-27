import MyCoderCore
import MyCoderStorage

extension PassiveRecordedFileLabels {
    /// - Input: recorded operation and category inferred from its relative path.
    /// - Output: localized caption.
    /// - What: describe a successful byte change only when it has evidence.
    /// - Dependencies: passive journal.
    func caption(_ row: PassiveRecordedFileJournal.Row) -> String {
        let kind = switch row.fileCategory {
        case .source: source
        case .test: test
        case .documentation: documentation
        case .other: other
        }
        guard let change = row.change else { return kind }
        return kind + " · " + (change.isCreation ? created : changed)
    }
}
