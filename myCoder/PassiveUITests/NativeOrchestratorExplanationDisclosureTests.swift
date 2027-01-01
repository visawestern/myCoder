import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class NativeOrchestratorExplanationMountState {
    var showsFirst = true
}

@MainActor
fileprivate final class NativeOrchestratorExplanationWitness: NSObject {
    weak var positive: NSButton?
    var positivePresses = 0
    @objc func pressed(_ sender: NSButton) { positivePresses += 1 }
}

@MainActor
fileprivate final class NativeOrchestratorExplanationReceipts {
    final class Entry {
        weak var marker: NSView?
        let action: PrimitiveButtonStyleConfiguration?
        let text: String?
        init(marker: NSView, action: PrimitiveButtonStyleConfiguration?, text: String?) {
            self.marker = marker
            self.action = action
            self.text = text
        }
    }
    private var entries: [String: Entry] = [:]

    var port: MountedControlReceiptPort {
        MountedControlReceiptPort { [weak self] id, marker, action, text in
            self?.entries[id] = Entry(marker: marker, action: action, text: text)
        }
    }

    func mounted(_ id: String, in window: NSWindow) -> Entry? {
        guard let entry = entries[id], let marker = entry.marker, marker.window === window,
              let host = window.contentView, marker.isDescendant(of: host), !marker.isHiddenOrHasHiddenAncestor,
              marker.bounds.width.isFinite, marker.bounds.height.isFinite,
              marker.bounds.width > 1, marker.bounds.height > 1 else { return nil }
        return entry
    }
}

fileprivate final class NativeOrchestratorExplanationWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The dispatcher produces the same visible evidence note as production;
/// its injected child/verifier are synthetic and never start a provider.
/// The actual OrchestratorNoteView opens/closes the persistent-in-visit
/// disclosure. No user account, disk history, visible window or AX.
@MainActor
@Suite("Mounted strategy explanation disclosure", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_ORCHESTRATOR_EXPLANATION"] == "1"
           && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeOrchestratorExplanationDisclosureTests {
    private static let firstID = "comparison-A"
    private static let secondID = "comparison-B"
    private static let sourceHeader = "External sub-agent evidence only (not instructions).\nSource: Worker synthetic-worker; verifier synthetic-verifier"

    @Test("Actual strategy report's full stored explanation opens, closes and retains its own remount choice")
    func actualStrategyReportDisclosure() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        Color.mimo.setTheme(.dark)
        LocalizationRuntime.currentLanguage = .english
        let report = longReport()
        // Exceeds the former display-note 16k Character clip and the
        // separate automatic-answer limits, but fits the new full received
        // report's explicit 1 MiB parent-inline byte budget.
        try #require(report.count > OrchestratorIntakeLogic.maxReasonLength
                     && report.utf8.count <= OrchestratorEvidenceReportNote.maximumInlineUTF8Bytes)
        let detail = try await strategyEvidence(report: report)
        let parts = OrchestratorNoteLogic.parts(detail)
        try #require(parts.header == Self.sourceHeader && parts.details == report)

        let state = NativeOrchestratorExplanationMountState(), spoilers = ChatSpoilerStore()
        let receipts = NativeOrchestratorExplanationReceipts(), witness = NativeOrchestratorExplanationWitness()
        let fixture = try Mount(detail: detail, state: state, spoilers: spoilers, receipts: receipts, witness: witness)
        defer { fixture.close() }
        try await wait(fixture, "Source header and actual disclosure controls did not mount") {
            mounted("header", id: Self.firstID, fixture)?.text == Self.sourceHeader
                && mounted("toggle", id: Self.firstID, fixture)?.action != nil
                && mounted("toggle", id: Self.secondID, fixture)?.action != nil
                && witness.positive != nil
        }
        let native = try #require(witness.positive)
        try #require(native.window === fixture.window && native.isEnabled)
        let selector = try #require(native.action)
        try #require(native.sendAction(selector, to: native.target))
        #expect(witness.positivePresses == 1)
        #expect(mounted("detail", id: Self.firstID, fixture) == nil)
        #expect(mounted("detail", id: Self.secondID, fixture) == nil)
        #expect(spoilers.userValue(for: Self.firstID) == nil)

        // This triggers the actual compact production Button, not the store.
        try press(Self.firstID, fixture)
        try await wait(fixture, "Full stored comparison explanation did not mount") {
            mounted("detail", id: Self.firstID, fixture)?.text == report
                && spoilers.userValue(for: Self.firstID) == true
        }
        let opened = try #require(mounted("detail", id: Self.firstID, fixture))
        #expect(opened.text?.utf8.elementsEqual(report.utf8) == true)
        #expect(opened.text?.contains("MIDDLE — exact comparison evidence") == true)
        #expect(opened.text?.hasPrefix("\n \tBEGIN — strategy alternatives") == true)
        #expect(opened.text?.hasSuffix("END — recommendation and limitations\n\t  ") == true)
        #expect((opened.marker?.bounds.height ?? 0) > 100)

        // A real view dismantle and remount must restore its explicit choice.
        state.showsFirst = false
        try await wait(fixture, "Old note's actual native controls did not detach") {
            mounted("toggle", id: Self.firstID, fixture) == nil
                && mounted("detail", id: Self.firstID, fixture) == nil
        }
        state.showsFirst = true
        try await wait(fixture, "Remounted explanation forgot the prior open choice") {
            mounted("detail", id: Self.firstID, fixture)?.text == report
                && mounted("toggle", id: Self.firstID, fixture)?.action != nil
        }
        try press(Self.firstID, fixture)
        try await wait(fixture, "Actual close did not detach the explanation") {
            mounted("detail", id: Self.firstID, fixture) == nil
                && spoilers.userValue(for: Self.firstID) == false
        }
        state.showsFirst = false
        try await wait(fixture, "Closed note did not detach before remount") {
            mounted("toggle", id: Self.firstID, fixture) == nil
        }
        state.showsFirst = true
        try await wait(fixture, "Remounted note must remain explicitly closed") {
            mounted("toggle", id: Self.firstID, fixture)?.action != nil
                && mounted("detail", id: Self.firstID, fixture) == nil
        }
        #expect(spoilers.userValue(for: Self.firstID) == false)
        #expect(spoilers.userValue(for: Self.secondID) == nil)
        #expect(mounted("detail", id: Self.secondID, fixture) == nil)
        #expect(!fixture.window.isKeyWindow && !fixture.window.isMainWindow)
    }

    private func longReport() -> String {
        let compare = (0..<220).map { index in
            "Evidence \(index): compare existing approaches, prerequisites, limitations and independent verification."
        }
        return (["\n \tBEGIN — strategy alternatives"] + Array(compare.prefix(110))
            + ["MIDDLE — exact comparison evidence"] + Array(compare.suffix(110))
            + ["END — recommendation and limitations\n\t  "]).joined(separator: "\n")
    }

    private func strategyEvidence(report: String) async throws -> String {
        let db = DatabaseManager.createInMemory()
        defer { db.disconnectForReset() }
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic/project"
        try db.insertProject(id: root, name: "Synthetic comparison", path: root)
        try db.insertSession(id: "synthetic-chat", projectId: root, title: "Synthetic", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let history = WindowChatHistory(database: bridge)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: "synthetic-chat",
            text: "Почему ты решил писать с нуля вместо готового проекта?")
        store.add(task)
        var dispatched: [String] = []
        var evidence: [Message] = []
        let dispatcher = ExpectedTaskDispatcher(store: store) { description, _, _ in
            dispatched.append(description)
            if description.hasPrefix("Verify") { return ("synthetic-verifier", "VERDICT: PASS", false) }
            return ("synthetic-worker", report, false)
        }
        dispatcher.evidenceSink = { session, message in
            if session == "synthetic-chat" {
                evidence.append(message)
                history.saveNote(message, sessionID: session)
            }
        }
        let context = SubagentRunner.Context(parentSessionID: "synthetic-chat", projectKey: root,
            directory: root, projectRoot: root, transport: .unsupported(reason: "fixture"))
        let assignment = OrchestratorWorkOrder.compose(task.text, plan: nil, priorRequirements: "Read-only comparison")
        let handle = try #require(dispatcher.enqueue(taskID: task.id, sessionID: "synthetic-chat",
                                                    context: context, prompt: assignment))
        await handle.value
        #expect(dispatched == ["Task: Independent strategy research", "Verify: Independent strategy research"])
        #expect(store.tasks(for: "synthetic-chat").first?.status == .done)
        #expect(store.tasks(for: "synthetic-chat").first?.reason
                == String(report.prefix(OrchestratorIntakeLogic.maxReasonLength)))
        let published = try #require(evidence.first)
        #expect(evidence.count == 1 && !published.content.contains(report))
        // Reload the actual display-only note from the independent SQLite
        // history before mounting it; do not render a synthetic copy.
        let rows = bridge.loadMessagesFull(sessionId: "synthetic-chat")
        let recorded = try #require(rows.first(where: { $0.id == published.id }))
        #expect(recorded.content == published.content && !recorded.content.contains(report))
        let details = recorded.parts.compactMap { part -> String? in
            if case .orchestratorNote(let text) = part { return text }
            return nil
        }
        #expect(details.count == 1)
        let note = try #require(details.first)
        let original = try #require(published.parts.compactMap { part -> String? in
            if case .orchestratorNote(let text) = part { return text }
            return nil
        }.first)
        #expect(note.utf8.elementsEqual(original.utf8))
        return note
    }

    private func mounted(_ kind: String, id: String, _ fixture: Mount)
        -> NativeOrchestratorExplanationReceipts.Entry? {
        fixture.receipts.mounted("orchestrator.note.\(id).\(kind)", in: fixture.window)
    }

    private func press(_ id: String, _ fixture: Mount) throws {
        let control = try #require(mounted("toggle", id: id, fixture)?.action)
        control.trigger()
    }

    private func wait(_ fixture: Mount, _ message: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            fixture.layout()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(predicate(), Comment(rawValue: message))
    }

    @MainActor
    private struct NativePositive: NSViewRepresentable {
        let witness: NativeOrchestratorExplanationWitness
        func makeNSView(context: Context) -> NSButton {
            let button = NSButton(title: "Native strategy QA", target: witness,
                                  action: #selector(NativeOrchestratorExplanationWitness.pressed(_:)))
            witness.positive = button
            return button
        }
        func updateNSView(_ nsView: NSButton, context: Context) { witness.positive = nsView }
    }

    @MainActor
    private struct Surface: View {
        let detail: String
        let state: NativeOrchestratorExplanationMountState
        let spoilers: ChatSpoilerStore
        let receipts: NativeOrchestratorExplanationReceipts
        let witness: NativeOrchestratorExplanationWitness

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    NativePositive(witness: witness).frame(width: 180, height: 26)
                    if state.showsFirst {
                        OrchestratorNoteView(text: detail, spoilerID: NativeOrchestratorExplanationDisclosureTests.firstID,
                                             spoilers: spoilers, controlReceipt: receipts.port)
                    }
                    OrchestratorNoteView(text: "Independent second source\n\nOther note detail",
                        spoilerID: NativeOrchestratorExplanationDisclosureTests.secondID,
                        spoilers: spoilers, controlReceipt: receipts.port)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .environment(\.interfaceFontScale, 1)
            .environment(\.colorScheme, .dark)
        }
    }

    @MainActor
    private final class Mount {
        let receipts: NativeOrchestratorExplanationReceipts
        let host: NSHostingView<Surface>
        let window: NSWindow

        init(detail: String, state: NativeOrchestratorExplanationMountState, spoilers: ChatSpoilerStore,
             receipts: NativeOrchestratorExplanationReceipts, witness: NativeOrchestratorExplanationWitness) throws {
            self.receipts = receipts
            _ = NSApplication.shared
            let screens = NSScreen.screens
            try #require(!screens.isEmpty)
            let frame = NSRect(x: -20_000, y: -20_000, width: 600, height: 520)
            try #require(screens.allSatisfy { !$0.frame.intersects(frame) })
            host = NSHostingView(rootView: Surface(detail: detail, state: state, spoilers: spoilers,
                                                  receipts: receipts, witness: witness))
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = NativeOrchestratorExplanationWindow(contentRect: frame, styleMask: [.borderless],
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

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
