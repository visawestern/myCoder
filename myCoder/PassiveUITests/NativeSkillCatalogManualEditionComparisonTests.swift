import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderUI

@MainActor @Observable
fileprivate final class ManualEditionComparisonFixture {
    var browser: SkillCatalogManualBrowseState
    init(inventory: SkillCatalogManualInventory) {
        var state = SkillCatalogManualBrowseState(inventory: inventory)
        state.setStack("swift")
        state.setTask("project-planning")
        state.setVersionFilter(.declared("1.0"))
        browser = state
    }
}

fileprivate struct ManualEditionControlKey: Hashable {
    let id: String
    let revision: UUID
}

@MainActor
fileprivate final class ManualEditionComparisonReceipt {
    var actions: [ManualEditionControlKey: PrimitiveButtonStyleConfiguration] = [:]
    var marker: NSView?

    func height(in window: NSWindow) -> CGFloat? {
        guard let marker, marker.window === window, marker.bounds.width > 600,
              marker.bounds.height.isFinite, marker.bounds.height > 4 else { return nil }
        return marker.bounds.height
    }
}

fileprivate struct ManualEditionComparisonCaptureStyle: PrimitiveButtonStyle {
    let key: ManualEditionControlKey
    let receipt: ManualEditionComparisonReceipt
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { receipt.actions[key] = configuration }
    }
}

fileprivate struct ManualEditionComparisonMarker: NSViewRepresentable {
    let receipt: ManualEditionComparisonReceipt
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        receipt.marker = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { receipt.marker = view }
}

fileprivate struct ManualEditionComparisonProbe: View {
    let fixture: ManualEditionComparisonFixture
    let receipt: ManualEditionComparisonReceipt
    private let palette = SkillCatalogReferencePalette(textPrimary: .white, textSecondary: .gray,
        textMuted: .gray, surface: .black, border: .white)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkillCatalogReferenceResultList(page: fixture.browser.page,
                presentedRevision: fixture.browser.revision, expandedManualID: fixture.browser.expandedManualID,
                comparison: fixture.browser.comparisonPresentation, language: .english, palette: palette,
                style: { id, revision in ManualEditionComparisonCaptureStyle(
                    key: .init(id: id, revision: revision), receipt: receipt) },
                onToggle: { id, revision in fixture.browser.toggleManualDetail(cardID: id, presentedRevision: revision) },
                onCompare: { action, presented in fixture.browser.applyManualComparison(action, presented: presented) })
                .frame(width: 820)
                .fixedSize(horizontal: false, vertical: true)
                .background(ManualEditionComparisonMarker(receipt: receipt))
            Spacer(minLength: 0)
        }
        .padding(12)
        .environment(\.interfaceFontScale, 1)
        .environment(\.layoutDirection, .leftToRight)
    }
}

fileprivate final class ManualEditionComparisonWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Actual manual edition comparison", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_REFERENCE_METADATA"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeSkillCatalogManualEditionComparisonTests {
    @Test("Real detail and same-guide version buttons compare only the current explicitly chosen editions")
    func opensComparison() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let document = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: AgentResourceCatalog.catalogBundle)
        #expect(document.catalog == active && active.skills.count == 52 && active.mcpServers.count == 26)
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        let fixture = ManualEditionComparisonFixture(inventory: inventory)
        let receipt = ManualEditionComparisonReceipt()
        let window = mount(ManualEditionComparisonProbe(fixture: fixture, receipt: receipt))
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let firstID = "manual-reference:manual-swift-architecture-planning@1.0"
        let secondID = "manual-reference:manual-swift-architecture-planning@1.1"
        let choiceID = "manual-comparison:edition:" + secondID
        let detailKey = ManualEditionControlKey(id: firstID, revision: fixture.browser.revision)
        #expect(fixture.browser.page.cards.map(\.id) == [firstID])
        #expect(fixture.browser.comparisonPresentation == nil)
        try await wait(window) { receipt.actions[detailKey] != nil }
        let detail = try #require(receipt.actions[detailKey])
        detail.trigger()
        let first = try #require(fixture.browser.comparisonPresentation)
        #expect(first.anchor.id == firstID && first.options.map(\.id) == [secondID] && first.second == nil)
        let firstChoiceKey = ManualEditionControlKey(id: choiceID, revision: first.receipt.controlsRevision)
        try await wait(window) { receipt.actions[firstChoiceKey] != nil }
        let baseline = try await height(window, receipt: receipt)
        let firstChoice = try #require(receipt.actions[firstChoiceKey])
        fixture.browser.applyManualComparison(.choose(firstID), presented: first.receipt)
        fixture.browser.applyManualComparison(.choose("verification-before-completion"), presented: first.receipt)
        fixture.browser.applyManualComparison(.choose("manual-reference:manual-rust-architecture-planning@1.0"),
                                               presented: first.receipt)
        #expect(fixture.browser.comparisonPresentation?.second == nil)
        firstChoice.trigger()
        try await wait(window) {
            fixture.browser.comparisonPresentation?.second?.id == secondID
                && (receipt.height(in: window) ?? 0) > baseline + 100
        }
        let pair = try #require(fixture.browser.comparisonPresentation)
        #expect(pair.anchor.manualReference?.editedAt == "2026-12-25")
        #expect(pair.second?.manualReference?.editedAt == "2026-12-26")
        #expect(pair.anchor.provenance.version == "1.0" && pair.second?.provenance.version == "1.1")
        let olderSupport = try #require(pair.anchor.manualReference?.stackSupport)
        let newerSupport = try #require(pair.second?.manualReference?.stackSupport)
        #expect(olderSupport.range == nil && olderSupport.evidence == nil)
        #expect(newerSupport.range == "Только пример myCoder (Package.swift): swift-tools-version: 6.0; минимальная цель macOS 26.0")
        #expect(newerSupport.evidence == nil)
        #expect(newerSupport.lines(language: .english).last == "Compatibility unverified")
        #expect(pair.anchor.provenance.declaredSource != pair.second?.provenance.declaredSource)
        #expect(pair.anchor.provenance.declaredRequirements != pair.second?.provenance.declaredRequirements)
        #expect(fixture.browser.page.cards.map(\.id) == [firstID])
        let clearKey = ManualEditionControlKey(id: "manual-comparison:clear", revision: pair.receipt.controlsRevision)
        try await wait(window) { receipt.actions[clearKey] != nil }
        let clear = try #require(receipt.actions[clearKey])
        clear.trigger()
        try await wait(window) { fixture.browser.comparisonPresentation?.second == nil }
        firstChoice.trigger()
        #expect(fixture.browser.comparisonPresentation?.second == nil)
        detail.trigger()
        #expect(fixture.browser.comparisonPresentation == nil)
        detail.trigger()
        let reopened = try #require(fixture.browser.comparisonPresentation)
        #expect(reopened.receipt.detailVisit != first.receipt.detailVisit)
        firstChoice.trigger()
        clear.trigger()
        #expect(fixture.browser.comparisonPresentation?.second == nil)
        let reopenedKey = ManualEditionControlKey(id: choiceID, revision: reopened.receipt.controlsRevision)
        try await wait(window) { receipt.actions[reopenedKey] != nil }
        let reopenedChoice = try #require(receipt.actions[reopenedKey])
        fixture.browser.setVersionFilter(.all)
        fixture.browser.setVersionFilter(.declared("1.0"))
        let returnedKey = ManualEditionControlKey(id: firstID, revision: fixture.browser.revision)
        try await wait(window) { receipt.actions[returnedKey] != nil }
        let returnedDetail = try #require(receipt.actions[returnedKey])
        returnedDetail.trigger()
        let returned = try #require(fixture.browser.comparisonPresentation)
        reopenedChoice.trigger()
        #expect(fixture.browser.comparisonPresentation?.second == nil)
        let freshKey = ManualEditionControlKey(id: choiceID, revision: returned.receipt.controlsRevision)
        try await wait(window) { receipt.actions[freshKey] != nil }
        let fresh = try #require(receipt.actions[freshKey])
        fresh.trigger()
        try await wait(window) { fixture.browser.comparisonPresentation?.second?.id == secondID }
        #expect(fixture.browser.page.cards.map(\.id) == [firstID])
    }

    // All values are invented specifically for this isolated fixture, not
    // observations of a real stack. Verify the actual comparison control
    // and its mounted layout, alongside the exact projected status strings.
    @Test("Mounted comparison keeps dated synthetic evidence with its own edition and unknown stays unknown")
    func comparesSyntheticStackEvidence() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let source = String(repeating: "Synthetic proof source ", count: 10) + "end"
        let outcome = String(repeating: "Synthetic observable result ", count: 12) + "end"
        let inventory = try syntheticStackInventory(source: source, outcome: outcome)
        let fixture = ManualEditionComparisonFixture(inventory: inventory)
        let receipt = ManualEditionComparisonReceipt()
        let window = mount(ManualEditionComparisonProbe(fixture: fixture, receipt: receipt))
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let prefix = "manual-reference:manual-synthetic-stack-status@"
        let anchorID = prefix + "1.0"
        let verifiedID = prefix + "0.9"
        let unknownID = prefix + "1.1"
        #expect(fixture.browser.page.cards.map(\.id) == [anchorID])
        let detailKey = ManualEditionControlKey(id: anchorID, revision: fixture.browser.revision)
        try await wait(window) { receipt.actions[detailKey] != nil }
        let detail = try #require(receipt.actions[detailKey])
        detail.trigger()
        let initial = try #require(fixture.browser.comparisonPresentation)
        let unknownKey = ManualEditionControlKey(id: "manual-comparison:edition:" + unknownID,
                                                 revision: initial.receipt.controlsRevision)
        try await wait(window) { receipt.actions[unknownKey] != nil }
        let initialHeight = try await height(window, receipt: receipt)
        let unknownChoice = try #require(receipt.actions[unknownKey])
        unknownChoice.trigger()
        try await wait(window) {
            fixture.browser.comparisonPresentation?.second?.id == unknownID
                && (receipt.height(in: window) ?? 0) > initialHeight + 100
        }
        let unknownPair = try #require(fixture.browser.comparisonPresentation)
        let unknownHeight = try await height(window, receipt: receipt)
        #expect(unknownPair.second?.manualReference?.stackSupport.lines(language: .english) ==
                ["Declared stack versions: Fixture stack 8.0", "Compatibility unverified"])
        let verifiedKey = ManualEditionControlKey(id: "manual-comparison:edition:" + verifiedID,
                                                  revision: unknownPair.receipt.controlsRevision)
        try await wait(window) { receipt.actions[verifiedKey] != nil }
        let verifiedChoice = try #require(receipt.actions[verifiedKey])
        verifiedChoice.trigger()
        // The cards otherwise have identical fields. The additional
        // wrapped evidence lines occupy real space in the mounted pair.
        try await wait(window) {
            fixture.browser.comparisonPresentation?.second?.id == verifiedID
                && (receipt.height(in: window) ?? 0) > unknownHeight + 68
        }
        let pair = try #require(fixture.browser.comparisonPresentation)
        let verified = try #require(pair.second?.manualReference)
        #expect(pair.anchor.provenance.version == "1.0")
        #expect(pair.second?.provenance.version == "0.9")
        #expect(pair.second?.provenance.declaredSource == "Synthetic fixture guide")
        #expect(verified.author == "Synthetic fixture author" && verified.editedAt == "2026-12-20")
        #expect(verified.stackSupport.lines(language: .english) == [
            "Declared stack versions: Fixture stack 8.0", "Verified for this stack · 2026-12-21", source, outcome
        ])
        #expect(pair.anchor.manualReference?.stackSupport.lines(language: .english) ==
                ["Declared stack versions: Fixture stack 9.0", "Compatibility unverified"])
        #expect(pair.anchor.manualReference?.stackSupport.evidence == nil)
        unknownChoice.trigger()
        #expect(fixture.browser.comparisonPresentation?.second?.id == verifiedID)
        let returnedKey = ManualEditionControlKey(id: "manual-comparison:edition:" + unknownID,
                                                  revision: pair.receipt.controlsRevision)
        try await wait(window) { receipt.actions[returnedKey] != nil }
        let returnedChoice = try #require(receipt.actions[returnedKey])
        returnedChoice.trigger()
        try await wait(window) {
            fixture.browser.comparisonPresentation?.second?.id == unknownID
                && abs((receipt.height(in: window) ?? 0) - unknownHeight) <= 1
        }
        #expect(fixture.browser.comparisonPresentation?.second?.manualReference?.stackSupport.evidence == nil)
        #expect(fixture.browser.page.cards.map(\.id) == [anchorID])
    }

    private func syntheticStackInventory(source: String, outcome: String) throws -> SkillCatalogManualInventory {
        let records: [[String: Any]] = ["1.0", "0.9", "1.1"].map { version in
            let range = version == "1.0" ? "Fixture stack 9.0" : "Fixture stack 8.0"
            var support: [String: Any] = ["range": range]
            if version == "0.9" {
                support["evidence"] = [
                    "guideID": "manual-synthetic-stack-status", "version": version, "range": range,
                    "decision": "verified",
                    "observation": ["recordedAt": "2026-12-21", "source": source, "outcome": outcome]
                ] as [String: Any]
            }
            return [
                "id": "manual-synthetic-stack-status", "version": version,
                "name": "Synthetic comparison fixture", "category": "Synthetic",
                "description": "Test-only edition with invented evidence.",
                "stackTags": ["swift"], "taskTags": ["project-planning"],
                "author": "Synthetic fixture author", "editedAt": "2026-12-20", "source": "Synthetic fixture guide",
                "guideSections": ["example": "Fixture example", "qualityChecks": ["Fixture check"],
                                  "limitations": ["Only a synthetic test"], "stackSupport": support] as [String: Any]
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1, "updatedAt": "2026-12-20", "skills": [], "mcpServers": [], "manualReferences": records
        ] as [String: Any])
        let document = try SkillCatalogReferenceDocument.decode(data)
        return SkillCatalogManualInventory(skills: document.skills, manualReferences: document.manualReferences)
    }

    private func mount<V: View>(_ content: V) -> NSWindow {
        let frame = NSRect(x: -20_000, y: -20_000, width: 900, height: 1_100)
        let window = ManualEditionComparisonWindow(contentRect: frame, styleMask: [.borderless],
                                                    backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func wait(_ window: NSWindow, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }

    private func height(_ window: NSWindow, receipt: ManualEditionComparisonReceipt) async throws -> CGFloat {
        let deadline = ContinuousClock.now + .seconds(4)
        var previous: CGFloat?
        var count = 0
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if let value = receipt.height(in: window) {
                count = previous.map { abs($0 - value) <= 1 } == true ? count + 1 : 1
                previous = value
                if count >= 3 { return value }
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        throw CancellationError()
    }
}

@Suite("Manual edition comparison bounded selection")
struct SkillCatalogManualEditionComparisonTests {
    @Test("Only displayed same-guide choices compare; bounded page changes invalidate old controls")
    func boundedChoices() throws {
        let records: [[String: Any]] = (0..<205).map { number in
            ["id": "manual-fixture", "version": "1.\(number)", "name": "Fixture edition",
             "category": "Manual", "description": "Declared reference", "stackTags": ["swift"],
             "taskTags": ["planning"]]
        } + [["id": "manual-other", "version": "1.0", "name": "Other guide", "category": "Manual",
              "description": "Different guide", "stackTags": ["swift"], "taskTags": ["planning"]]]
        let data = try JSONSerialization.data(withJSONObject: ["version": 2, "updatedAt": "2026-12-26", "skills": [],
                                                                 "mcpServers": [], "manualReferences": records] as [String: Any])
        let document = try SkillCatalogReferenceDocument.decode(data)
        let inventory = SkillCatalogManualInventory(skills: document.skills, manualReferences: document.manualReferences)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        browser.setVersionFilter(.declared("1.0"))
        let anchor = "manual-reference:manual-fixture@1.0"
        let last = "manual-reference:manual-fixture@1.204"
        browser.toggleManualDetail(cardID: anchor, presentedRevision: browser.revision)
        let first = try #require(browser.comparisonPresentation)
        #expect(first.options.count == 100 && first.pageCount == 3 && first.totalOptions == 204)
        #expect(first.firstDisplayed == 1 && first.lastDisplayed == 100)
        browser.applyManualComparison(.choose(last), presented: first.receipt)
        #expect(browser.comparisonPresentation?.second == nil)
        browser.applyManualComparison(.selectPage(2), presented: first.receipt)
        let final = try #require(browser.comparisonPresentation)
        #expect(final.options.count == 4 && final.firstDisplayed == 201 && final.lastDisplayed == 204)
        browser.applyManualComparison(.choose(last), presented: first.receipt)
        #expect(browser.comparisonPresentation?.second == nil)
        browser.applyManualComparison(.choose(last), presented: final.receipt)
        let chosen = try #require(browser.comparisonPresentation)
        #expect(chosen.second?.id == last)
        #expect(chosen.second?.manualReference?.author == nil && chosen.second?.manualReference?.editedAt == nil)
        #expect(chosen.second?.provenance.declaredRequirements == nil && chosen.second?.provenance.declaredSource == nil)
        browser.applyManualComparison(.selectPage(0), presented: chosen.receipt)
        #expect(browser.comparisonPresentation?.second?.id == last)
    }
}
