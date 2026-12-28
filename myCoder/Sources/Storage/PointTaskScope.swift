import Foundation
import MyCoderCore

/// Project chats can own a file journal. Standalone chats only own task records.
package protocol PointTaskReadingScope: Sendable {
    var sessionID: String { get }
    var projectRoot: String { get }
    var files: PassiveRecordedFileJournalScope? { get }
}

extension PassiveRecordedFileJournalScope: PointTaskReadingScope {
    package var files: Self? { self }
}

package struct PointTaskScope: PointTaskReadingScope, Equatable {
    package let sessionID: String
    package let projectRoot: String
    package let files: PassiveRecordedFileJournalScope?
    package var capturedRoot: String { files?.projectRoot ?? "" }

    package init?(sessionID: String?, projectRoot: String?, workspaceRoot: String?) {
        if projectRoot == ChatSession.standaloneProjectKey {
            guard workspaceRoot == nil, let sessionID, !sessionID.isEmpty,
                  sessionID.utf8.count <= 1_024, !sessionID.utf8.contains(0) else { return nil }
            self.sessionID = sessionID
            self.projectRoot = ChatSession.standaloneProjectKey
            files = nil
        } else {
            guard let scope = PassiveRecordedFileJournalScope(sessionID: sessionID, projectRoot: projectRoot,
                                                              workspaceRoot: workspaceRoot) else { return nil }
            self.sessionID = scope.sessionID
            self.projectRoot = scope.projectRoot
            files = scope
        }
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID.utf8.elementsEqual(rhs.sessionID.utf8) && lhs.files == rhs.files
    }
}
