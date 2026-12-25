import Foundation

extension MessageStore {
    /// Read-only passive prerequisite: the existing local navigator must have
    /// finished its own generic source publication before a new source proof
    /// can be requested. This flag never suppresses that publisher.
    package var passiveLocalNavigatorReady: Bool {
        feeds[visibleKey]?.navigatorPresentation == .complete && openingNavigatorRead == nil
    }
}
