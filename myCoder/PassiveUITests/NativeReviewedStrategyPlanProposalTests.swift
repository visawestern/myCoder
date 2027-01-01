import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

@MainActor
fileprivate final class ReviewedProposalReceipts {
    final class Entry {
        weak var marker: NSView?
        let action: PrimitiveButtonStyleConfiguration?
        let text: String?
        init(_ marker: NSView, _ action: PrimitiveButtonStyleConfiguration?, _ text: String?) {
            self.marker = marker
            self.action = action
            self.text = text
        }
    }
    private var entries: [String: Entry] = [:]
    var port: MountedControlReceiptPort {
        .init { [weak self] id, marker, action, text in
            self?.entries[id] = Entry(marker, action, text)
        }
    }

    func mounted(_ id: String, window: NSWindow) -> Entry? {
        guard let entry = entries[id], let marker = entry.marker, marker.window === window,
              let content = window.contentView, marker.isDescendant(of: content),
              !marker.isHiddenOrHasHiddenAncestor, marker.bounds.width > 1, marker.bounds.height > 1
        else { return nil }
        return entry
    }
}

fileprivate final class ReviewedProposalOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
@Suite("Mounted typed reviewed plan presentation", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_STRATEGY_PROPOSAL"] == "1"
           && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeReviewedStrategyPlanProposalTests {
    @Test("Actual proposal disclosure shows every typed field, independent saved review and historical base")
    func actualTypedDiffDisclosure() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        let step = StrategyPlanStep(key: "N2", title: "Reuse candidate", detail: "<inert>\nFull typed explanation",
            acceptance: ["A1: exact behavior", "A2: independent validation"], dependsOn: ["N1"])
        let change = StrategyPlanChange(additions: [step], prerequisites: [.init(pendingTask: "N3", newRequirement: "N2")])
        let current = try proposal(id: "current", status: .currentBase, change: change)
        let old = try proposal(id: "historic", status: .historicalBase, change: change)
        let receipts = ReviewedProposalReceipts()
        let fixture = try Mount(current: current, old: old, receipts: receipts)
        defer { fixture.close() }
        try await wait(fixture) {
            fixture.mounted("current.status")?.text == "Base matched at last read"
                && fixture.mounted("historic.status")?.text == "Предыдущая проверка — базовый план изменён или неполон"
                && fixture.mounted("current.toggle")?.action != nil
                && fixture.mounted("historic.toggle")?.action != nil
        }
        #expect(fixture.mounted("current.step.0.detail") == nil)
        #expect(fixture.mounted("historic.step.0.detail") == nil)
        let action = try #require(fixture.mounted("current.toggle")?.action)
        action.trigger()
        try await wait(fixture) {
            fixture.mounted("current.step.0.detail")?.text == step.detail
                && fixture.mounted("current.prerequisite.0")?.text == "N3 ← N2"
        }
        #expect(fixture.mounted("current.base")?.text == "Base revision 7: synthetic-base")
        #expect(fixture.mounted("current.worker")?.text == "Research agent: synthetic-worker")
        #expect(fixture.mounted("current.verifier")?.text == "Independent verifier: synthetic-verifier")
        #expect(fixture.mounted("current.digest")?.text == "SHA-256: " + current.candidateDigest)
        #expect(fixture.mounted("current.notice")?.text == ReviewedStrategyPlanLabels.localized(.english).notice)
        #expect(fixture.mounted("current.step.0.title")?.text == "N2: Reuse candidate")
        #expect(fixture.mounted("current.step.0.criteria")?.text == "Acceptance criteria:\nA1: exact behavior\nA2: independent validation")
        #expect(fixture.mounted("current.step.0.dependencies")?.text == "Depends on: N1")
        #expect(fixture.mounted("historic.step.0.detail") == nil)
        let close = try #require(fixture.mounted("current.toggle")?.action)
        close.trigger()
        try await wait(fixture) { fixture.mounted("current.step.0.detail") == nil }
        let historic = try #require(fixture.mounted("historic.toggle")?.action)
        historic.trigger()
        try await wait(fixture) { fixture.mounted("historic.step.0.detail")?.text == step.detail }
        #expect(fixture.mounted("historic.notice")?.text == ReviewedStrategyPlanLabels.localized(.russian).notice)
        #expect(fixture.mounted("current.step.0.detail") == nil)
        #expect(!fixture.window.isKeyWindow && !fixture.window.isMainWindow)
    }

    @Test("Actual accepted project graph disclosure displays reloaded revision and real checklist data")
    func acceptedGraphDisclosure() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        let prior = ReviewedAcceptedProjectPlan.Node(id: "old", key: "N1", title: "Keep existing work",
            detail: "Original detail", status: "done", acceptanceCriteria: ["Original check"], unparsedCriteria: nil,
            dependsOn: [])
        let added = ReviewedAcceptedProjectPlan.Node(id: "new", key: "N2", title: "Add reuse path",
            detail: "Exact persisted work", status: "pending", acceptanceCriteria: ["New check"], unparsedCriteria: nil,
            dependsOn: ["N1"])
        let plan = ReviewedAcceptedProjectPlan(proposalID: "current", revisionID: "accepted-revision",
            version: 8, requirementsCount: 1, nodes: [prior, added])
        let change = StrategyPlanChange(additions: [])
        let candidate = try proposal(id: "hidden", status: .historicalBase, change: change)
        let fixture = try Mount(current: candidate, old: candidate, receipts: ReviewedProposalReceipts(), accepted: plan)
        defer { fixture.close() }
        try await wait(fixture) {
            fixture.mountedAccepted("revision")?.text == "Accepted revision 8: accepted-revision"
                && fixture.mountedAccepted("counts")?.text == "Requirements: 1 · Tasks: 2"
                && fixture.mountedAccepted("toggle")?.action != nil
        }
        #expect(fixture.mountedAccepted("node.0.title") == nil)
        let action = try #require(fixture.mountedAccepted("toggle")?.action)
        action.trigger()
        try await wait(fixture) {
            fixture.mountedAccepted("node.0.title")?.text == "1. N1: Keep existing work"
                && fixture.mountedAccepted("node.1.dependencies")?.text == "Depends on: N1"
        }
        #expect(fixture.mountedAccepted("node.0.status")?.text == "✅ Done")
        #expect(fixture.mountedAccepted("node.0.criteria")?.text == "Acceptance criteria:\nOriginal check")
        #expect(fixture.mountedAccepted("node.1.title")?.text == "2. N2: Add reuse path")
        #expect(fixture.mountedAccepted("node.1.status")?.text == "⬜ Waiting")
        #expect(fixture.mountedAccepted("node.1.detail")?.text == "Exact persisted work")
        #expect(fixture.mountedAccepted("node.1.criteria")?.text == "Acceptance criteria:\nNew check")
        #expect(fixture.mountedAccepted("notice")?.text == ReviewedAcceptedProjectPlanLabels.localized(.english).notice)
        let close = try #require(fixture.mountedAccepted("toggle")?.action)
        close.trigger()
        try await wait(fixture) { fixture.mountedAccepted("node.0.title") == nil }
        #expect(!fixture.window.isKeyWindow && !fixture.window.isMainWindow)
    }


    @Test("Mounted shared project checklist displays current tasks independently of originating approval or proposal",
          arguments: [SharedActiveProjectPlanSnapshot.Provenance.currentRevision, .acceptedGraphChanged, .acceptedReceiptUnavailable])
    func sharedCurrentGraphDisclosure(provenance: SharedActiveProjectPlanSnapshot.Provenance) async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory()
        defer { db.disconnectForReset() }
        let generation = try #require(db.startupReadReceipt)
        let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let owner = OrdinaryStoredHistoryOwner(sessionID: "sibling-B", storedProjectID: "/synthetic/Shared",
            storedDirectory: "/synthetic/Shared")
        let first = TaskGuidanceStoredReviewPlan.Item(id: "PREP", title: "Reuse prepared work", status: "done",
            dependsOn: [], acceptanceCriteria: ["Preserve original"], isActive: false)
        let second = TaskGuidanceStoredReviewPlan.Item(id: "N1", title: "Current execution", status: "running",
            dependsOn: ["PREP"], acceptanceCriteria: ["Actual criterion"], isActive: true)
        let plan = SharedActiveProjectPlanSnapshot(owner: owner, storage: storage, revisionID: "current-revision",
            version: 9, items: [first, second], provenance: provenance)
        let candidate = try proposal(id: "origin-private", status: .historicalBase, change: .init(additions: []))
        let fixture = try Mount(current: candidate, old: candidate, receipts: ReviewedProposalReceipts(), shared: plan)
        defer { fixture.close() }
        try await wait(fixture) {
            fixture.mountedShared("revision")?.text == "Revision 9: current-revision"
                && fixture.mountedShared("count")?.text == "Tasks: 2"
                && fixture.mountedShared("toggle")?.action != nil
        }
        #expect(fixture.mountedShared("node.0.title") == nil)
        let action = try #require(fixture.mountedShared("toggle")?.action)
        action.trigger()
        try await wait(fixture) {
            fixture.mountedShared("node.0.status")?.text == "✅ Done"
                && fixture.mountedShared("node.1.dependencies")?.text == "Depends on: PREP"
        }
        #expect(fixture.mountedShared("node.1.title")?.text == "2. N1: Current execution")
        #expect(fixture.mountedShared("node.1.status")?.text == "▶ Running")
        #expect(fixture.mountedShared("node.1.criteria")?.text == "Acceptance criteria:\nActual criterion")
        let labels = SharedActiveProjectPlanLabels.localized(.english)
        #expect(fixture.mountedShared("notice")?.text == labels.notice)
        switch provenance {
        case .currentRevision: #expect(fixture.mountedShared("provenance") == nil)
        case .acceptedGraphChanged: #expect(fixture.mountedShared("provenance")?.text == labels.changed)
        case .acceptedReceiptUnavailable: #expect(fixture.mountedShared("provenance")?.text == labels.receiptUnavailable)
        default: Issue.record("Unexpected fixture provenance")
        }
        #expect(fixture.mounted("origin-private.toggle") == nil)
        #expect(fixture.mountedAccepted("revision") == nil)
        let close = try #require(fixture.mountedShared("toggle")?.action)
        close.trigger()
        try await wait(fixture) { fixture.mountedShared("node.0.title") == nil }
    }

    @Test("Same exact project acceptance epochs refresh siblings without other projects or retired DB identities")
    func sharedProjectEpochs() throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory(), oldDB = DatabaseManager.createInMemory()
        defer { db.disconnectForReset(); oldDB.disconnectForReset() }
        let generation = try #require(db.startupReadReceipt)
        let retired = try #require(oldDB.startupReadReceipt)
        let root = "/synthetic/caf\u{00E9}"
        let alias = "/synthetic/cafe\u{0301}"
        let one = UUID(), two = UUID(), other = UUID()
        func entry(_ session: String, _ path: String, _ projectID: String,
                   _ stamp: DatabaseStartupReadReceipt, _ epoch: UUID) -> SharedProjectPlanRefreshLogic.Entry {
            .init(owner: .init(sessionID: session, storedProjectID: projectID, storedDirectory: path),
                generation: stamp, epoch: epoch)
        }
        let originA = entry("A", root, root, generation, one)
        let before = SharedProjectPlanRefreshLogic.epochs(root: root, generation: generation, entries: [originA])
        let siblingB = entry("B", root, root, generation, two)
        let ignored = [entry("C", alias, alias, generation, other),
                       entry("D", root, alias, generation, other),
                       entry("E", root, root, retired, other)]
        let after = SharedProjectPlanRefreshLogic.epochs(root: root, generation: generation,
            entries: ignored + [siblingB, originA, originA])
        #expect(before == [one])
        #expect(after.count == 2 && Set(after) == Set([one, two]))
        #expect(after != before)
        #expect(SharedProjectPlanRefreshLogic.epochs(root: alias, generation: generation, entries: [originA]).isEmpty)
        #expect(SharedProjectPlanRefreshLogic.epochs(root: root, generation: retired, entries: [siblingB]).isEmpty)
    }


    @Test("Mounted current plan withdraws old accepted graph on shared read failure and shows current saved progress after recovery")
    func acceptedGraphRequiresCurrentSharedRead() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory()
        defer { db.disconnectForReset() }
        let generation = try #require(db.startupReadReceipt)
        let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let owner = OrdinaryStoredHistoryOwner(sessionID: "origin-A", storedProjectID: "/synthetic/Shared",
            storedDirectory: "/synthetic/Shared")
        let candidate = try proposal(id: "old-review", status: .historicalBase, change: .init(additions: []))
        let node = ReviewedAcceptedProjectPlan.Node(id: "first", key: "N1", title: "Verified accepted work",
            detail: "Original detail", status: "done", acceptanceCriteria: ["Original check"], unparsedCriteria: nil,
            dependsOn: [])
        let accepted = ReviewedAcceptedProjectPlan(proposalID: candidate.id, revisionID: "accepted-revision",
            version: 8, requirementsCount: 1, nodes: [node])
        let receipt = StrategyPlanAcceptanceReceipt(proposalID: candidate.id, revisionID: accepted.revisionID,
            version: accepted.version, alreadyCommitted: false)
        let origin = ReviewedStrategyPlanSnapshot(owner: owner, storage: storage, proposals: [candidate],
            acceptedPlan: accepted, hasOlderCandidates: false)
        let first = TaskGuidanceStoredReviewPlan.Item(id: "N1", title: "Verified accepted work", status: "done",
            dependsOn: [], acceptanceCriteria: ["Original check"], isActive: false)
        let matching = SharedActiveProjectPlanSnapshot(owner: owner, storage: storage,
            revisionID: accepted.revisionID, version: accepted.version, items: [first], provenance: .acceptedReceiptMatched)
        let initial = GraphState(proposals: origin, shared: matching, receipt: receipt,
            storage: storage, sharedUnavailable: false)
        let fixture = try Mount(current: candidate, old: candidate, receipts: ReviewedProposalReceipts(), graph: initial)
        defer { fixture.close() }
        try await wait(fixture) {
            fixture.mountedAccepted("revision")?.text == "Accepted revision 8: accepted-revision"
                && fixture.mounted("old-review.status")?.text == ReviewedStrategyPlanLabels.localized(.english).historicalBase
        }
        let failed = GraphState(proposals: origin, shared: nil, receipt: receipt, storage: storage, sharedUnavailable: true)
        fixture.updateGraph(failed)
        try await wait(fixture) {
            fixture.mountedAccepted("revision") == nil
                && fixture.mountedGraph("shared-unavailable")?.text == SharedActiveProjectPlanLabels.localized(.english).unavailable
                && fixture.mountedGraph("accepted-unavailable")?.text == ReviewedAcceptedProjectPlanLabels.localized(.english).unavailable
        }
        #expect(fixture.mountedShared("revision", revisionID: accepted.revisionID) == nil)
        #expect(fixture.mounted("old-review.status")?.text == ReviewedStrategyPlanLabels.localized(.english).historicalBase)
        let progressed = TaskGuidanceStoredReviewPlan.Item(id: "N1", title: "Verified accepted work", status: "running",
            dependsOn: [], acceptanceCriteria: ["Original check"], isActive: true)
        let live = SharedActiveProjectPlanSnapshot(owner: owner, storage: storage,
            revisionID: accepted.revisionID, version: accepted.version, items: [progressed], provenance: .acceptedGraphChanged)
        fixture.updateGraph(.init(proposals: origin, shared: live, receipt: receipt, storage: storage, sharedUnavailable: false))
        try await wait(fixture) {
            fixture.mountedAccepted("revision") == nil
                && fixture.mountedShared("revision", revisionID: accepted.revisionID)?.text == "Revision 8: accepted-revision"
                && fixture.mountedGraph("shared-unavailable") == nil
        }
        let open = try #require(fixture.mountedShared("toggle", revisionID: accepted.revisionID)?.action)
        open.trigger()
        try await wait(fixture) {
            fixture.mountedShared("node.0.status", revisionID: accepted.revisionID)?.text == "▶ Running"
        }
        #expect(fixture.mountedShared("provenance", revisionID: accepted.revisionID)?.text == SharedActiveProjectPlanLabels.localized(.english).changed)
        #expect(!fixture.window.isKeyWindow && !fixture.window.isMainWindow)
    }

    private struct GraphState {
        let proposals: ReviewedStrategyPlanSnapshot
        let shared: SharedActiveProjectPlanSnapshot?
        let receipt: StrategyPlanAcceptanceReceipt
        let storage: LocalCommandStorageStamp
        let sharedUnavailable: Bool
    }

    private func proposal(id: String, status: ReviewedStrategyPlanProposal.Status,
                          change: StrategyPlanChange) throws -> ReviewedStrategyPlanProposal {
        .init(id: id, baseRevisionID: "synthetic-base", baseVersion: 7, workerID: "synthetic-worker",
              verifierID: "synthetic-verifier", candidateDigest: try StrategyPlanCandidateProof.digest(change),
              change: change, status: status)
    }

    private func wait(_ fixture: Mount, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            fixture.layout()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }

    @MainActor private struct Surface: View {
        let current: ReviewedStrategyPlanProposal
        let old: ReviewedStrategyPlanProposal
        let receipts: ReviewedProposalReceipts
        let accepted: ReviewedAcceptedProjectPlan?
        let shared: SharedActiveProjectPlanSnapshot?
        let graph: GraphState?
        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let graph {
                        ReviewedPlanGraphPresentation(proposals: graph.proposals, shared: graph.shared,
                            expectedReceipt: graph.receipt, acceptanceStorage: graph.storage,
                            sharedUnavailable: graph.sharedUnavailable, appearance: .init(theme: .dark, language: .english),
                            controlReceipt: receipts.port)
                        ReviewedStrategyPlanProposalView(proposal: current, appearance: .init(theme: .dark, language: .english),
                            controlReceipt: receipts.port)
                    } else if let shared {
                        SharedActiveProjectPlanView(plan: shared, appearance: .init(theme: .dark, language: .english),
                            controlReceipt: receipts.port)
                    } else if let accepted {
                        ReviewedAcceptedProjectPlanView(plan: accepted, appearance: .init(theme: .dark, language: .english),
                            controlReceipt: receipts.port)
                    } else {
                        ReviewedStrategyPlanProposalView(proposal: current, appearance: .init(theme: .dark, language: .english),
                            controlReceipt: receipts.port)
                        ReviewedStrategyPlanProposalView(proposal: old, appearance: .init(theme: .paper, language: .russian),
                            controlReceipt: receipts.port)
                    }
                }
                .padding(12)
            }.environment(\.interfaceFontScale, 1)
        }
    }

    @MainActor private final class Mount {
        let receipts: ReviewedProposalReceipts
        let host: NSHostingView<Surface>
        let window: NSWindow

        init(current: ReviewedStrategyPlanProposal, old: ReviewedStrategyPlanProposal,
             receipts: ReviewedProposalReceipts, accepted: ReviewedAcceptedProjectPlan? = nil,
             shared: SharedActiveProjectPlanSnapshot? = nil, graph: GraphState? = nil) throws {
            self.receipts = receipts
            _ = NSApplication.shared
            let screens = NSScreen.screens
            try #require(!screens.isEmpty)
            let frame = NSRect(x: -20_000, y: -20_000, width: 600, height: 520)
            try #require(screens.allSatisfy { !$0.frame.intersects(frame) })
            host = NSHostingView(rootView: Surface(current: current, old: old, receipts: receipts,
                accepted: accepted, shared: shared, graph: graph))
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = ReviewedProposalOffscreenWindow(contentRect: frame, styleMask: [.borderless],
                                                     backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
                window.orderBack(nil)
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                             && !window.isKeyWindow && !window.isMainWindow)
            } catch {
                close()
                throw error
            }
        }
        func layout() {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        func mounted(_ id: String) -> ReviewedProposalReceipts.Entry? {
            receipts.mounted("strategy.proposal." + id, window: window)
        }
        func mountedAccepted(_ id: String) -> ReviewedProposalReceipts.Entry? {
            receipts.mounted("strategy.accepted.accepted-revision." + id, window: window)
        }
        func mountedShared(_ id: String, revisionID: String = "current-revision") -> ReviewedProposalReceipts.Entry? {
            receipts.mounted("strategy.shared." + revisionID + "." + id, window: window)
        }
        func mountedGraph(_ id: String) -> ReviewedProposalReceipts.Entry? {
            receipts.mounted("strategy.graph." + id, window: window)
        }
        func updateGraph(_ graph: GraphState) {
            let old = host.rootView
            host.rootView = Surface(current: old.current, old: old.old, receipts: receipts,
                                    accepted: old.accepted, shared: old.shared, graph: graph)
        }
        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
