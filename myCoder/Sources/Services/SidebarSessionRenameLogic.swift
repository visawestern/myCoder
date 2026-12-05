import Foundation

/// Keeps the in-memory caches in step with renames done from anywhere
/// (sidebar row, tab context menu, command palette).
///
/// The sidebar tree is built from per-project and project-less caches, and
/// the title bar holds its own tab list — a rename that only touches the
/// current project's `sessions` array leaves the rest showing the old title.
enum SidebarSessionRenameLogic {
    static func renaming(id: String, title: String, in sessions: [ChatSession]) -> [ChatSession] {
        sessions.map { session in
            guard session.id == id, session.title != title else { return session }
            var renamed = session
            renamed.title = title
            return renamed
        }
    }

    static func renaming(
        id: String,
        title: String,
        in sessionsByProject: [String: [ChatSession]]
    ) -> [String: [ChatSession]] {
        sessionsByProject.mapValues { renaming(id: id, title: title, in: $0) }
    }
}
