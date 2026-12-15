import Foundation

/// Global reference for local API server access. Set during app startup.
/// Main-actor isolated: the server reads it on the main actor, so the
/// reference can never be observed while it is being replaced.
@MainActor
package var __myCoderAppState: AppState?

package struct PendingSpecNodePrompt: Equatable {
    package let id: String
    package let sessionID: String
    package let text: String

    package init(id: String, sessionID: String, text: String) {
        self.id = id
        self.sessionID = sessionID
        self.text = text
    }
}

package enum ProjectCreationMode: String, CaseIterable {
    case empty
    case wizard
}

