import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI
import MyCoderStorageTestSupport
import MyCoderTestSupport

/// Exercises real save failure and the production warning view without
/// launching a provider, touching the user's DB, or waiting on a busy lock.
@MainActor
@Suite("History save warning reaches the rendered chat")
struct ChatHistorySaveWarningRenderTests {
    @Test("A refused write shows the warning only in its chat until the same row saves")
    func visibleOnlyForUnsavedHistory() throws {
        let home = try TestDatabaseScratch.directory("render-history-save-warning")
        defer { TestDatabaseScratch.cleanup(home) }
        let database = DatabaseManager(inMemory: true)
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: home)
        let store = MessageStore(bridge: bridge)
        let owner = "fixture-owner"
        let other = "fixture-other"
        let id = "fixture-warning-message"
        store.currentSessionID = owner
        store.append(Message(id: "fixture-saved", role: .user, content: "Existing text", isFinished: true), to: owner)
        let baseline = warningHeight(for: store)
        #expect(!store.hasUnsavedHistoryChanges)

        // The fault is local to this in-memory connection and returns immediately.
        try database.exec("PRAGMA query_only = ON")
        let errors = SendableBox<[String]>([])
        AppLog.$failureSink.withValue({ line in errors.mutate { $0.append(line) } }) {
            store.append(Message(id: id, role: .user, content: "Unsaved text", isFinished: true), to: owner)
        }
        #expect(errors.value.count == 1)
        #expect(errors.value.first?.contains("Save message to chat history") == true)
        #expect(store.message(id: id)?.content == "Unsaved text")
        #expect(try database.query("SELECT id FROM messages WHERE id = 'fixture-warning-message'").isEmpty)
        #expect(try database.query("SELECT content FROM messages WHERE id = 'fixture-saved'").first?.first as? String
                == "Existing text")
        #expect(warningHeight(for: store) > baseline + 12)

        store.currentSessionID = other
        #expect(abs(warningHeight(for: store) - baseline) < 0.5)
        store.currentSessionID = owner
        #expect(warningHeight(for: store) > baseline + 12)

        try database.exec("PRAGMA query_only = OFF")
        store.update(id: id) { $0.content = "Explicitly saved text" }
        #expect(try database.query("SELECT content FROM messages WHERE id = 'fixture-warning-message'").first?.first
                as? String == "Explicitly saved text")
        #expect(abs(warningHeight(for: store) - baseline) < 0.5)
    }

    /// - Input: current message store shared by the SQLite write and warning view.
    /// - Output: the height of the production warning plus a fixed 1pt baseline.
    /// - What: layout, not a string lookup or a boolean mock, determines visibility.
    /// - Dependencies: NSHostingView, ChatHistorySaveWarning.
    private func warningHeight(for store: MessageStore) -> CGFloat {
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Color.clear.frame(height: 1)
            ChatHistorySaveWarning(isVisible: store.hasUnsavedHistoryChanges)
        }.frame(width: 650))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }
}
