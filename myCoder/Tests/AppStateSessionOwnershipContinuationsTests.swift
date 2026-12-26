import Foundation
import Observation
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite("Session selection and storage keep their owner through Observation")
struct AppStateSessionOwnershipContinuationsTests {
    private final class Witness<Value: Sendable>: Sendable {
        let value: Mutex<Value>
        init(_ initial: Value) { value = Mutex(initial) }
    }

    @Test("An abandoned switch does not restore or unarchive its old chat", arguments: ["other", "none", "away-and-back"])
    func staleNavigationStopsBeforeEffects(reentry: String) async throws {
        let (state, db) = try stateWithArchivedChat()
        withObservationTracking {
            _ = state.selectedSessionID
        } onChange: {
            MainActor.assumeIsolated {
                switch reentry {
                case "other": state.selectedSession = ChatSession(id: "c")
                case "none": state.selectedSession = nil
                default:
                    state.selectedSession = ChatSession(id: "c")
                    state.selectedSession = ChatSession(id: "b")
                }
            }
        }
        var completed = 0
        state.selectSession(ChatSession(id: "b"), afterStableSelection: { completed += 1 })

        // The final ID may be b again, but the initiating selection no longer owns it.
        #expect(completed == 0)
        let expected = reentry == "other" ? "c" : (reentry == "none" ? nil : "b")
        #expect(state.selectedSessionID == expected)
        // The selection entry point always fills this cache, even for an empty checklist.
        #expect(state.stepsBySessionID["b"] == nil)
        for _ in 0..<8 { await Task.yield() }
        #expect(try db.getAllSessionsAcrossProjects().first { $0.id == "b" }?.isArchived == true)
    }

    @Test("Only a genuine navigation completion grants the observation-only diagnostic")
    func normalNavigationCompletesDiagnosticOnce() throws {
        let (state, _) = try stateWithArchivedChat()
        var selected: [WorkspaceSceneBackendVisit] = []
        let original = state.workspaceSceneBackendVisit
        state.selectSession(ChatSession(id: "b"), afterStableSelection: {
            selected.append(state.workspaceSceneBackendVisit)
        })
        #expect(state.selectedSessionID == "b")
        #expect(state.stepsBySessionID["b"]?.isEmpty == true)
        #expect(state.workspaceSceneBackendVisit != original)
        #expect(selected == [state.workspaceSceneBackendVisit])
        state.selectSession(ChatSession(id: "b"), afterStableSelection: {
            selected.append(state.workspaceSceneBackendVisit)
        })
        #expect(selected == [state.workspaceSceneBackendVisit])
    }

    @Test("Synchronous directory ABA leaves original selection effects intact but cannot seal a diagnostic")
    func nestedDirectoryABARejectsDiagnosticCompletion() throws {
        let (state, _) = try stateWithArchivedChat()
        let target = try #require(state.sessions.first { $0.id == "b" })
        let directory = target.directory
        let initialVisit = state.workspaceSceneBackendVisit
        let initialRevision = state.sessionRecords.selectionEpoch
        withObservationTracking {
            _ = state.selectedSessionID
        } onChange: {
            MainActor.assumeIsolated {
                state.updateSessionRecord(id: "b") { $0.directory = directory + "/another-visit" }
                state.updateSessionRecord(id: "b") { $0.directory = directory }
            }
        }
        var completed = 0
        state.selectSession(target, afterStableSelection: { completed += 1 })

        #expect(state.selectedSessionID == "b")
        #expect(state.selectedSession?.directory == directory)
        #expect(state.sessionRecords.selectionEpoch == initialRevision &+ 1)
        #expect(state.workspaceSceneBackendVisit.chatOwnershipEpoch == initialVisit.chatOwnershipEpoch &+ 3)
        // The ordinary active selection still completed; only its diagnostic is denied.
        #expect(state.stepsBySessionID["b"]?.isEmpty == true)
        #expect(completed == 0)
    }

    @Test("An explicit same-ID selection still restores and unarchives its chat")
    func sameIdentityRetainsValidNavigation() async throws {
        let (state, db) = try stateWithArchivedChat()
        state.selectedSession = ChatSession(id: "b")
        #expect(state.stepsBySessionID["b"] == nil)
        state.selectSession(ChatSession(id: "b"))
        #expect(state.selectedSessionID == "b")
        #expect(state.stepsBySessionID["b"]?.isEmpty == true)

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        let archived = { try db.getAllSessionsAcrossProjects().first { $0.id == "b" }?.isArchived }
        while try archived() == true, clock.now < deadline { await Task.yield() }
        #expect(try archived() == false)
    }

    @Test("A nested goal edit is the last persisted write, also after reload")
    func nestedGoalWinsBothMemoryAndSQLite() throws {
        let (state, db) = try stateWithArchivedChat()
        let observed = Witness<String?>(nil)
        withObservationTracking {
            _ = state.currentSessionGoal
        } onChange: {
            MainActor.assumeIsolated {
                do {
                    let saved = try db.getSessionGoal(sessionId: "a")
                    observed.value.withLock { $0 = saved }
                } catch {
                    Issue.record("Could not read the committed goal: \(error)")
                }
                state.setCurrentSessionGoal("Inner")
            }
        }

        state.setCurrentSessionGoal("Outer")
        #expect(observed.value.withLock { $0 } == "Outer")
        #expect(state.currentSessionGoal == "Inner")
        #expect(try db.getSessionGoal(sessionId: "a") == "Inner")
        #expect(try db.getSessionGoal(sessionId: "b") == nil)
        let reopened = AppState(defaults: TestDefaults("goal-reopen"), databaseBridge: DatabaseBridge(db: db))
        reopened.sessions = reopened.databaseBridge.loadStandaloneSessionTree().roots
        let restored: ChatSession = try #require(reopened.sessions.first { $0.id == "a" })
        reopened.selectedSession = restored
        #expect(reopened.currentSessionGoal == "Inner")
    }

    @Test("A nested edit reaches a rows observer installed after the first rows signal")
    func newlyAttachedObserverSeesNestedRowsWrite() throws {
        let (state, _) = try stateWithArchivedChat()
        let lateRows = Witness(0)
        withObservationTracking {
            _ = state.selectedSession?.title
        } onChange: {
            MainActor.assumeIsolated {
                withObservationTracking {
                    #expect(state.sessions.first?.title == "Outer")
                } onChange: {
                    lateRows.value.withLock { $0 += 1 }
                }
                state.updateSessionRecord(id: "a") { $0.title = "Inner" }
            }
        }

        state.updateSessionRecord(id: "a") { $0.title = "Outer" }
        #expect(state.sessions.first?.title == "Inner")
        #expect(lateRows.value.withLock { $0 } == 1)
    }

    @Test("A nested context choice wins both the selected row and its saved fallback")
    func nestedContextModeSavesLatestChoice() throws {
        let (state, db) = try stateWithArchivedChat()
        let calls = Witness(0)
        withObservationTracking {
            _ = state.contextMode // Initially inherited: observes both window owners.
        } onChange: {
            let first = calls.value.withLock { $0 += 1; return $0 == 1 }
            guard first else { return }
            MainActor.assumeIsolated { state.contextMode = .orchestrator }
        }

        state.contextMode = .pointContext
        #expect(state.contextMode == .orchestrator)
        #expect(state.defaults.string(forKey: ContextMode.storageKey) == ContextMode.orchestrator.rawValue)
        #expect(try db.getAllSessionsAcrossProjects().first { $0.id == "a" }?.contextMode == ContextMode.orchestrator.rawValue)
        #expect(try db.getAllSessionsAcrossProjects().first { $0.id == "b" }?.contextMode == nil)
        #expect(calls.value.withLock { $0 } == 1)
    }

    @Test("A nested model choice cannot be overwritten in SQLite by the earlier row delivery")
    func nestedModelChoiceSavesLatestPair() throws {
        let (state, db) = try stateWithArchivedChat()
        withObservationTracking {
            _ = state.selectedSession?.modelID
        } onChange: {
            MainActor.assumeIsolated {
                state.selectedModel = "Inner model"
                state.selectedProviderID = "Inner provider"
                state.persistSelectionToSelectedSession()
            }
        }

        state.selectedModel = "Outer model"
        state.selectedProviderID = "Outer provider"
        state.persistSelectionToSelectedSession()
        let saved = try #require(db.getAllSessionsAcrossProjects().first { $0.id == "a" })
        #expect(saved.modelId == "Inner model" && saved.providerId == "Inner provider")
        #expect(state.selectedSession?.modelID == "Inner model" && state.selectedSession?.providerID == "Inner provider")
    }

    /// - Input: none.
    /// - Output: a window with three local fixture chats and an isolated database.
    /// - What: seeds an archived row and selects a separate in-memory chat without starting navigation.
    /// - Dependencies: DatabaseManager.createInMemory, AppState.
    private func stateWithArchivedChat() throws -> (AppState, DatabaseManager) {
        let db = DatabaseManager.createInMemory()
        let state = AppState(defaults: TestDefaults("session-continuations"), databaseBridge: DatabaseBridge(db: db))
        let key = ChatSession.standaloneProjectKey
        for id in ["a", "b", "c"] {
            try db.insertSession(id: id, projectId: key, title: id, directory: key)
        }
        try db.archiveSession(id: "b")
        // Keeping the cache's routing neutral exercises only the chat-selection transition.
        state.sessions = [ChatSession(id: "a"), ChatSession(id: "b"), ChatSession(id: "c")]
        state.selectedSession = state.sessions.first
        return (state, db)
    }
}
