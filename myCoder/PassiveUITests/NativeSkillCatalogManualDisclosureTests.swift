import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderUI

@MainActor @Observable
fileprivate final class ManualReferenceDisclosureFixture {
    var browser: SkillCatalogManualBrowseState
    init(inventory: SkillCatalogManualInventory) {
        var state = SkillCatalogManualBrowseState(inventory: inventory)
        state.setVersionFilter(.declared("1.0"))
        state.setStack("html")
        browser = state
    }
}

/// The actual reference result list and its real Button action, mounted with
/// the bundled local resource and explicit appearance. No profile or network.
@MainActor
@Suite("Mounted manual reference detail disclosure", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_REFERENCE_METADATA"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeSkillCatalogManualDisclosureTests {
    @Test("Explicit details expand one exact edition; filtered and stale actions cannot reopen it")
    func opensOnlyCurrentManualEdition() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let document = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        let fixture = ManualReferenceDisclosureFixture(inventory: inventory)
        let receipt = Receipt()
        let mount = Mount(Probe(fixture: fixture, receipt: receipt))
        defer { mount.close() }
        let source = "manual-reference:manual-static-html-source-reading@1.0"
        let render = "manual-reference:manual-pwa-render-planning@1.0"
        let original = fixture.browser.revision
        let sourceKey = Key(id: source, revision: original)
        let renderKey = Key(id: render, revision: original)
        #expect(Set(fixture.browser.page.cards.map(\.id)) == Set([source, render]))
        #expect(fixture.browser.expandedManualID == nil)
        try await wait(mount) {
            receipt.actions[sourceKey] != nil && receipt.actions[renderKey] != nil
                && receipt.height(in: mount.window) != nil
        }
        let baseline = try await stableHeight(mount, receipt: receipt)
        let oldSource = try #require(receipt.actions[sourceKey])
        let oldRender = try #require(receipt.actions[renderKey])
        oldSource.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == source
                && (receipt.height(in: mount.window) ?? 0) > baseline + 60
        }
        oldRender.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == render
                && (receipt.height(in: mount.window) ?? 0) > baseline + 60
        }

        fixture.browser.setStack("pwa")
        let filtered = fixture.browser.revision
        let filteredKey = Key(id: render, revision: filtered)
        try await wait(mount) {
            fixture.browser.expandedManualID == nil && receipt.actions[filteredKey] != nil
                && (receipt.height(in: mount.window) ?? .infinity) < baseline
        }
        #expect(fixture.browser.page.cards.map(\.id) == [render])
        let filteredBaseline = try await stableHeight(mount, receipt: receipt)
        oldSource.trigger()
        oldRender.trigger()
        fixture.browser.toggleManualDetail(cardID: render, presentedRevision: original)
        fixture.browser.toggleManualDetail(cardID: source, presentedRevision: filtered)
        fixture.browser.toggleManualDetail(cardID: "verification-before-completion", presentedRevision: filtered)
        #expect(fixture.browser.expandedManualID == nil)
        let currentRender = try #require(receipt.actions[filteredKey])
        currentRender.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == render
                && (receipt.height(in: mount.window) ?? 0) > filteredBaseline + 60
        }

        fixture.browser.setStack("html")
        let returned = fixture.browser.revision
        let returnedKey = Key(id: source, revision: returned)
        try await wait(mount) {
            fixture.browser.expandedManualID == nil && receipt.actions[returnedKey] != nil
                && abs((receipt.height(in: mount.window) ?? 0) - baseline) <= 1
        }
        oldSource.trigger()
        #expect(fixture.browser.expandedManualID == nil)
        let newSource = try #require(receipt.actions[returnedKey])
        newSource.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == source
                && (receipt.height(in: mount.window) ?? 0) > baseline + 60
        }
        newSource.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == nil
                && abs((receipt.height(in: mount.window) ?? 0) - baseline) <= 1
        }
        #expect(Set(fixture.browser.page.cards.map(\.id)) == Set([source, render]))
    }

    @Test("An actual bundled skill annotation opens through its mounted result and never claims compatibility")
    func opensBundledSkillAnnotation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let document = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences,
            skillGuides: document.skillGuides)
        let fixture = ManualReferenceDisclosureFixture(inventory: inventory)
        fixture.browser.setStack("remotion")
        fixture.browser.setTask("video-composition")
        fixture.browser.setVersionFilter(.declared("1.0.0"))
        fixture.browser.setQuery("90 frames")
        let id = "remotion-video"
        #expect(fixture.browser.page.cards.map(\.id) == [id])
        let card = try #require(fixture.browser.page.cards.first)
        try assertBundledAnnotation(card)

        let receipt = Receipt()
        let mount = Mount(Probe(fixture: fixture, receipt: receipt))
        defer { mount.close() }
        let initial = Key(id: id, revision: fixture.browser.revision)
        try await wait(mount) {
            receipt.actions[initial] != nil && receipt.height(in: mount.window) != nil
        }
        let baseline = try await stableHeight(mount, receipt: receipt)
        let control = try #require(receipt.actions[initial])
        control.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == id
                && (receipt.height(in: mount.window) ?? 0) > baseline + 60
        }
        #expect(fixture.browser.comparisonPresentation == nil)
        control.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == nil
                && abs((receipt.height(in: mount.window) ?? 0) - baseline) <= 1
        }

        fixture.browser.setStack("pdf")
        #expect(fixture.browser.page.cards.isEmpty && fixture.browser.expandedManualID == nil)
        control.trigger()
        #expect(fixture.browser.expandedManualID == nil)
        fixture.browser.setStack("remotion")
        let returned = Key(id: id, revision: fixture.browser.revision)
        try await wait(mount) {
            receipt.actions[returned] != nil && fixture.browser.expandedManualID == nil
                && abs((receipt.height(in: mount.window) ?? 0) - baseline) <= 1
        }
        control.trigger()
        #expect(fixture.browser.expandedManualID == nil)
        let current = try #require(receipt.actions[returned])
        current.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == id
                && (receipt.height(in: mount.window) ?? 0) > baseline + 60
        }
    }

    @Test("The real bundled mismatch limitation expands in the manual reference result")
    func opensBundledSourceMismatch() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let document = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences,
            skillGuides: document.skillGuides)
        let fixture = ManualReferenceDisclosureFixture(inventory: inventory)
        fixture.browser.setStack("testing")
        fixture.browser.setTask("debugging")
        fixture.browser.setVersionFilter(.declared("1.0.0"))
        let id = "systematic-debugging"
        fixture.browser.setQuery(id)
        #expect(fixture.browser.page.cards.map(\.id) == [id])
        let card = try #require(fixture.browser.page.cards.first)
        let guide = try #require(card.catalogGuide)
        let limitation = "The bundled source file declares test-driven-development, not systematic-debugging. The original systematic-debugging source is unverified."
        let lines = SkillCatalogManualGuideSectionsDisplay.lines(guide.guideSections, language: .english)
        #expect(lines.first == "Declared limitations:\n• A timing coincidence alone does not identify the cause.\n• " + limitation)
        #expect(guide.stackSupport.lines(language: .english).last == "Compatibility unverified")
        #expect(guide.stackSupport.evidence == nil && card.manualReference == nil)

        let receipt = Receipt()
        let mount = Mount(Probe(fixture: fixture, receipt: receipt))
        defer { mount.close() }
        let key = Key(id: id, revision: fixture.browser.revision)
        try await wait(mount) {
            receipt.actions[key] != nil && receipt.height(in: mount.window) != nil
        }
        let baseline = try await stableHeight(mount, receipt: receipt)
        let control = try #require(receipt.actions[key])
        control.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == id
                && (receipt.height(in: mount.window) ?? 0) > baseline + 60
        }
        #expect(fixture.browser.comparisonPresentation == nil)
        control.trigger()
        try await wait(mount) {
            fixture.browser.expandedManualID == nil
                && abs((receipt.height(in: mount.window) ?? 0) - baseline) <= 1
        }
    }

    private func assertBundledAnnotation(_ card: SkillCatalogReferenceCard) throws {
        let guide = try #require(card.catalogGuide)
        let origin = try #require(guide.supplement)
        guard case .recorded(let sections) = guide.guideSections else {
            Issue.record("Bundled annotation is missing its declared guide sections")
            return
        }
        #expect(card.manualReference == nil)
        #expect(card.provenance.version == "1.0.0")
        #expect(card.provenance.declaredSource == "remotion-dev/remotion")
        #expect(guide.guideID == card.id && guide.stackTags == ["node", "react", "remotion"])
        #expect(sections.limitations == ["Preview timing can differ from exported frames when assets load late."])
        #expect(sections.qualityChecks == ["Verify frame count, frame rate, safe areas and the first and last rendered frames."])
        #expect(sections.example.contains("frames 0 and 89"))
        #expect(origin.author == "OpenAI Codex" && origin.revision == "1.0")
        #expect(SkillCatalogReferenceMetadataDisplay.originalSkillAuthor(card, language: .english)
                == "Original skill author: Not recorded")
        #expect(SkillCatalogReferenceMetadataDisplay.guideAuthor(guide, language: .english)
                == "Guide author: OpenAI Codex")
        #expect(origin.source.contains("skillGuides"))
        #expect(origin.review.outcome.contains("Runtime compatibility was outside this check."))
        #expect(guide.stackSupport.range == "node>=18" && guide.stackSupport.evidence == nil)
        #expect(guide.stackSupport.lines(language: .english) == [
            "Declared stack versions: node>=18", "Compatibility unverified"
        ])
    }

    private struct Key: Hashable {
        let id: String
        let revision: UUID
    }

    @MainActor
    private final class Receipt {
        var actions: [Key: PrimitiveButtonStyleConfiguration] = [:]
        var marker: NSView?

        func height(in window: NSWindow) -> CGFloat? {
            guard let marker, marker.window === window, marker.bounds.width > 250,
                  marker.bounds.height.isFinite, marker.bounds.height > 4 else { return nil }
            return marker.bounds.height
        }
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let key: Key
        let receipt: Receipt
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { receipt.actions[key] = configuration }
        }
    }

    private struct Marker: NSViewRepresentable {
        let receipt: Receipt
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            receipt.marker = view
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { receipt.marker = view }
    }

    private struct Probe: View {
        let fixture: ManualReferenceDisclosureFixture
        let receipt: Receipt
        private let palette = SkillCatalogReferencePalette(
            textPrimary: .white, textSecondary: .gray, textMuted: .gray,
            surface: .black, border: .white)

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                SkillCatalogReferenceResultList(page: fixture.browser.page,
                    presentedRevision: fixture.browser.revision, expandedManualID: fixture.browser.expandedManualID,
                    language: .english, palette: palette,
                    style: { id, revision in CaptureStyle(key: .init(id: id, revision: revision), receipt: receipt) },
                    onToggle: { id, revision in
                        fixture.browser.toggleManualDetail(cardID: id, presentedRevision: revision)
                    })
                    .frame(width: 420, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(Marker(receipt: receipt))
                Spacer(minLength: 0)
            }
            .padding(12)
            .environment(\.interfaceFontScale, 1)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let window: NSWindow
        init<V: View>(_ root: V) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 520, height: 1_200)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private func stableHeight(_ mount: Mount, receipt: Receipt) async throws -> CGFloat {
        let deadline = ContinuousClock.now + .seconds(4)
        var previous: CGFloat?
        var consistent = 0
        repeat {
            mount.window.contentView?.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let height = receipt.height(in: mount.window) {
                consistent = previous.map { abs(height - $0) <= 1 } == true ? consistent + 1 : 1
                previous = height
                if consistent >= 3 { return height }
            } else {
                consistent = 0
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        Issue.record("Manual reference list did not settle to a measured native height")
        throw CancellationError()
    }

    private func wait(_ mount: Mount, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            mount.window.contentView?.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}
