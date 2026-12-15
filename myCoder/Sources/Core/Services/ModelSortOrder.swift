import Foundation

package enum ModelSortOrder: String, CaseIterable, Identifiable {
    case name
    case context
    case reasoning
    case tools

    package var id: String { rawValue }
    package var title: String {
        switch self {
        case .name: return L.t(AppLocalizationKey.locSortName)
        case .context: return L.t(AppLocalizationKey.locSortContext)
        case .reasoning: return L.t(AppLocalizationKey.locSortReasoning)
        case .tools: return L.t(AppLocalizationKey.locSortTools)
        }
    }
}
