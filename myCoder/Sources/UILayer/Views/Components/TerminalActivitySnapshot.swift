import Foundation
import MyCoderServicesExecution

/// A terminal list belongs to a specific visit, not every visit to the same chat.
struct TerminalActivityScope: Equatable, Sendable {
    let owner: ObjectIdentifier
    let sessionID: String
    let sessionDirectory: String
    let selectionEpoch: UInt64
    let workspaceVisit: UUID
}

struct TerminalActivityRead: Equatable, Sendable {
    let scope: TerminalActivityScope
    private let nonce = UUID()

    /// - Input: the rows from the captured command center and current presentation identity.
    /// - Output: a snapshot only if this is still the latest read for the original visit.
    /// - What: prevents an older request from replacing a newer display, even on A → B → A.
    /// - Dependencies: TerminalActivityScope.
    func delivered(_ tasks: [BackgroundCommandTask], latest: TerminalActivityRead?,
                   liveScope: TerminalActivityScope?) -> TerminalActivitySnapshot? {
        guard self == latest, scope == liveScope else { return nil }
        return TerminalActivitySnapshot(scope: scope, tasks: tasks)
    }
}

struct TerminalActivitySnapshot: Equatable {
    private let scope: TerminalActivityScope
    private let tasks: [BackgroundCommandTask]

    /// - Input: the admitted visit and its filtered active command rows.
    /// - Output: an immutable display snapshot.
    /// - What: stores presentation data without modifying its command center.
    /// - Dependencies: BackgroundCommandTask.
    fileprivate init(scope: TerminalActivityScope, tasks: [BackgroundCommandTask]) {
        self.scope = scope
        self.tasks = tasks
    }

    /// - Input: the visit being rendered now.
    /// - Output: no rows for a successor visit, even before its read begins.
    /// - What: hides the previous chat immediately instead of waiting for an actor reply.
    /// - Dependencies: TerminalActivityScope.
    func visibleTasks(in liveScope: TerminalActivityScope?) -> [BackgroundCommandTask] {
        scope == liveScope ? tasks : []
    }
}
