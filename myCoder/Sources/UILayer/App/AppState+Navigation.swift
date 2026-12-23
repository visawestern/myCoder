import Foundation
import SwiftUI
import AppKit
import MyCoderCore

/// История переходов по рабочим областям.
extension AppState {
    /// Reset navigation to a safe state (used when the workspace is cleared,
    /// e.g. during a storage reset) so the UI can't observe an out-of-bounds
    /// index into navigationHistory. Internal so extensions (AppState+Database)
    /// can call it.
    /// - Input: нет
    /// - Output: нет
    /// - What: Reset navigation to a safe state (used when the workspace is cleared, e.g. during a storage reset) so the UI can't observe an out-of-bounds index into navigationHistory. Internal so extensions (AppState+Database) can call it.
    /// - Dependencies: нет
    package func clearNavigationHistory() {
        navigationLock.lock()
        navigationHistory = []
        navigationIndex = -1
        navigationLock.unlock()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: под lock откатывает историю навигации на шаг назад, если можно.
    /// - Dependencies: `navigationLock`, `navigationIndex`, `navigationHistory`.
    package func navigateBack() {
        navigationLock.lock()
        guard navigationIndex > 0 else {
            navigationLock.unlock()
            return
        }
        navigationIndex -= 1
        let ws = navigationHistory[navigationIndex]
        isNavigatingHistory = true
        navigationLock.unlock()
        selectWorkspace(ws)
        navigationLock.lock()
        isNavigatingHistory = false
        navigationLock.unlock()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: под lock двигает историю навигации вперёд, если можно.
    /// - Dependencies: `navigationLock`, `navigationIndex`, `navigationHistory`.
    package func navigateForward() {
        navigationLock.lock()
        guard navigationIndex < navigationHistory.count - 1 else {
            navigationLock.unlock()
            return
        }
        navigationIndex += 1
        let ws = navigationHistory[navigationIndex]
        isNavigatingHistory = true
        navigationLock.unlock()
        selectWorkspace(ws)
        navigationLock.lock()
        isNavigatingHistory = false
        navigationLock.unlock()
    }

    package var canNavigateBack: Bool {
        navigationLock.lock()
        defer { navigationLock.unlock() }
        return navigationIndex > 0 && navigationIndex < navigationHistory.count
    }

    package var canNavigateForward: Bool {
        navigationLock.lock()
        defer { navigationLock.unlock() }
        return navigationIndex < navigationHistory.count - 1 && navigationIndex >= 0 && navigationHistory.count > 0
    }
}

/// Records a user visit relative to the current entry, not to the old forward tail.
package enum ProjectNavigationBranch {
    /// - Input: selected project, ordered visits, and cursor (−1 when empty).
    /// - Output: updated visits and cursor, or nil when nothing changes.
    /// - What: preserves the past and replaces only the forward branch; refreshing
    ///   the current project does not create a visit or discard the forward branch.
    /// - Dependencies: Workspace.
    package static func visit(
        _ workspace: Workspace, in history: [Workspace], at index: Int
    ) -> (history: [Workspace], index: Int)? {
        guard history.indices.contains(index) else { return ([workspace], 0) }
        var visits = history
        if history[index].id == workspace.id {
            guard history[index] != workspace else { return nil }
            visits[index] = workspace
            return (visits, index)
        }
        // At the end this is an empty range: all existing visits are kept.
        visits.replaceSubrange((index + 1)..<visits.count, with: [workspace])
        return (visits, visits.count - 1)
    }
}
