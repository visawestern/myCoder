import Foundation

/// One flat, lazily rendered line of the dropdown: either a group header or a
/// model row. Keeping headers and rows in the same `LazyVStack` is what makes
/// every row an independent lazy item.
package enum ModelDropdownItem: Identifiable, Equatable {
    case groupHeader(key: String, prefix: String?, count: Int)
    case familyHeader(key: String, family: String, count: Int)
    case model(String)

    package var id: String {
        switch self {
        case .groupHeader(let key, _, _): return "header::\(key)"
        case .familyHeader(let key, _, _): return "family::\(key)"
        case .model(let modelID): return "model::\(modelID)"
        }
    }
}
