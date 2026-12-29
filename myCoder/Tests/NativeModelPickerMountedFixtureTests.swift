import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderUI

@MainActor
@Suite("Mounted inline model picker", .serialized, .timeLimit(.minutes(1)))
struct NativeModelPickerMountedFixtureTests {
    @Test("Search stays above rows; actual local actions preserve query and select exact provider model",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_MODEL_PICKER"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"),
          arguments: [AppLanguage.english, .russian])
    func searchAndReopen(language: AppLanguage) async throws {
        try #require(TestRunDetector.isRunningTests)
        let capture = Capture()
        let a = "synthetic-provider-a", b = "synthetic-provider-b"
        let models = (0..<80).map { "vendor/gpt-4-\(String(format: "%02d", $0))" }
        let initial = try #require(models.last)
        let selected = models[37]
        let bSelected = models[5]
        let fixture = ModelPickerMountedFixture(appearance: .init(theme: .dark, language: language),
            providerID: a, selectedModel: initial, models: models,
            control: { key, config in
                capture.buttons[key] = config
                if case let .chip(revision) = key { capture.revision = max(capture.revision ?? 0, revision) }
            },
            query: { provider, label, binding in
                capture.queries[provider] = (label, binding)
                capture.queryVisits[provider, default: 0] += 1
            },
            frame: { region, bounds in capture.frames[region] = bounds },
            empty: { capture.emptyLabel = $0 })
        let host = try Mount(ModelPickerDropdown(fixture: fixture).frame(width: 470, height: 500, alignment: .topLeading))
        defer { host.close() }

        try await activate(host, capture: capture) { .chip($0) }
        try await wait("last selected row revealed", host) {
            capture.visible(providerID: a, modelID: initial)
        }
        let openRevision = try #require(capture.revision)
        let header = try #require(capture.frames[.search(openRevision)])
        let viewport = try #require(capture.frames[.viewport(openRevision)])
        #expect(header.maxY <= viewport.minY + 1)
        #expect(header.height > 0 && viewport.height > 0)
        let query = try #require(capture.queries[a])
        #expect(query.0 == (language == .english ? "Filter models" : "Фильтр моделей"))
        query.1.wrappedValue = "gpt-4-37"
        try await wait("actual filtered row", host) {
            capture.visible(providerID: a, modelID: selected)
                && !capture.visible(providerID: a, modelID: initial)
        }
        try await activate(host, capture: capture) { .select($0, a, selected) }
        try await wait("selection dismisses real picker content", host) {
            fixture.selectedModel == selected && capture.revision.map { capture.frames[.viewport($0)] == nil } == true
        }
        try await activate(host, capture: capture) { .chip($0) }
        try await wait("reopen preserves query and selection", host) {
            capture.queries[a]?.1.wrappedValue == "gpt-4-37"
                && capture.visible(providerID: a, modelID: selected)
        }
        fixture.switchProvider(b, selectedModel: bSelected, models: models)
        try await wait("new provider has its own unfiltered draft and selected row", host,
                       details: { capture.diagnostic(providerID: b, modelID: bSelected) }) {
            capture.queries[b]?.1.wrappedValue == "" && capture.queryVisits[b, default: 0] > 0
                && capture.visible(providerID: b, modelID: bSelected)
        }
        let secondQuery = try #require(capture.queries[b]?.1)
        secondQuery.wrappedValue = "no-synthetic-model"
        try await wait("localized empty search result", host) {
            capture.emptyLabel == (language == .english ? "No models match this filter." : "Модели не соответствуют фильтру.")
                && capture.revision.map { capture.buttons[.clear($0)] != nil } == true
        }
        try await activate(host, capture: capture) { .clear($0) }
        try await wait("clear reveals the chosen row in B", host) {
            secondQuery.wrappedValue.isEmpty && capture.visible(providerID: b, modelID: bSelected)
        }
        let previousAVisits = capture.queryVisits[a, default: 0]
        fixture.switchProvider(a, selectedModel: selected, models: models)
        try await wait("A keeps its own original draft", host,
                       details: { capture.diagnostic(providerID: a, modelID: selected) }) {
            capture.queries[a]?.1.wrappedValue == "gpt-4-37"
                && capture.queryVisits[a, default: 0] > previousAVisits
                && capture.visible(providerID: a, modelID: selected)
        }
        try await activate(host, capture: capture) { .clear($0) }
        try await wait("clear restores the selected row in A", host) {
            capture.queries[a]?.1.wrappedValue == "" && capture.visible(providerID: a, modelID: selected)
        }
        #expect(host.window.alphaValue == 0 && !host.window.isKeyWindow && !host.window.isMainWindow)
    }

    @Test("At least four complete real model rows are visible at 85, 100 and 115 percent",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_MODEL_PICKER"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"),
          arguments: [CGFloat(0.85), 1.0, 1.15])
    func fourVisibleRows(scale: CGFloat) async throws {
        try #require(TestRunDetector.isRunningTests)
        let capture = Capture()
        let provider = "synthetic-layout-provider"
        let models = (0..<32).map { "vendor/gpt-4-\(String(format: "%02d", $0))" }
        let selected = models[16]
        let fixture = ModelPickerMountedFixture(appearance: .init(theme: .dark, language: .english),
            providerID: provider, selectedModel: selected, models: models,
            control: { key, config in
                capture.buttons[key] = config
                if case let .chip(revision) = key { capture.revision = max(capture.revision ?? 0, revision) }
            },
            query: { owner, label, binding in capture.queries[owner] = (label, binding) },
            frame: { region, bounds in capture.frames[region] = bounds },
            empty: { capture.emptyLabel = $0 })
        let host = try Mount(ModelPickerDropdown(fixture: fixture)
            .environment(\.interfaceFontScale, scale)
            .frame(width: 470, height: 500, alignment: .topLeading))
        defer { host.close() }
        try await activate(host, capture: capture) { .chip($0) }
        try await wait("four complete actual model rows at scale \(scale)", host,
                       details: { capture.diagnostic(providerID: provider, modelID: selected) }) {
            capture.visible(providerID: provider, modelID: selected)
                && capture.fullyVisibleModelIDs(providerID: provider).count >= 4
        }
        let fullyVisible = capture.fullyVisibleModelIDs(providerID: provider)
        #expect(fullyVisible.count >= 4)
        #expect(fullyVisible.allSatisfy { models.contains($0) })
        #expect(host.window.alphaValue == 0 && !host.window.isKeyWindow && !host.window.isMainWindow)
    }

    @MainActor private final class Capture {
        var buttons: [ModelPickerFixtureControl: PrimitiveButtonStyleConfiguration] = [:]
        var queries: [String: (String, Binding<String>)] = [:]
        var queryVisits: [String: Int] = [:]
        var frames: [ModelPickerFixtureRegion: CGRect] = [:]
        var emptyLabel: String?
        var revision: UInt64?
        func visible(providerID: String, modelID: String) -> Bool {
            guard let revision, let viewport = frames[.viewport(revision)],
                  let row = frames[.row(revision, providerID, modelID)], !row.isEmpty else { return false }
            return viewport.intersection(row).height >= min(row.height, 12)
        }

        /// Counts only distinct, wholly visible model rows in the actual scroll viewport.
        /// Group/family headers and pre-mounted offscreen rows are excluded.
        func fullyVisibleModelIDs(providerID: String) -> Set<String> {
            guard let revision, let viewport = frames[.viewport(revision)], !viewport.isEmpty else { return [] }
            return Set(frames.compactMap { region, row -> String? in
                guard case let .row(rowRevision, provider, modelID) = region,
                      rowRevision == revision, provider.utf8.elementsEqual(providerID.utf8),
                      !row.isEmpty else { return nil }
                let intersection = viewport.intersection(row)
                // Allow at most one point for native layout rounding; do not count clipped rows.
                guard !intersection.isNull, intersection.height + 1 >= row.height,
                      intersection.width + 1 >= row.width else { return nil }
                return modelID
            })
        }

        func diagnostic(providerID: String, modelID: String) -> String {
            let query = queries[providerID]?.1.wrappedValue
            let visibleRevision = revision
            let viewport = visibleRevision.flatMap { frames[.viewport($0)] }
            let target = visibleRevision.flatMap { frames[.row($0, providerID, modelID)] }
            let intersection = viewport.flatMap { view in target.map { view.intersection($0).height } }
            let rowCount = frames.keys.filter { region in
                guard case let .row(rowRevision, provider, _) = region else { return false }
                return rowRevision == visibleRevision && provider == providerID
            }.count
            return "queryCaptured=\(query != nil), queryEmpty=\(query?.isEmpty == true), queryVisits=\(queryVisits[providerID, default: 0]), revision=\(visibleRevision.map(String.init) ?? "nil"), viewportHeight=\(viewport?.height ?? 0), targetHeight=\(target?.height ?? 0), intersectionHeight=\(intersection ?? 0), mountedRows=\(rowCount), fullyVisibleRows=\(fullyVisibleModelIDs(providerID: providerID).count)"
        }
    }

    @MainActor private final class HiddenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor private final class Mount {
        let window: HiddenWindow
        init<V: View>(_ view: V) throws {
            _ = NSApplication.shared
            let screens = NSScreen.screens.map(\.frame)
            try #require(!screens.isEmpty)
            let x = (screens.map(\.minX).min() ?? 0) - 20_000
            let y = (screens.map(\.minY).min() ?? 0) - 20_000
            let rect = NSRect(x: x, y: y, width: 470, height: 500)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: rect.size)
            window = HiddenWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.contentView = host
            window.setFrameOrigin(rect.origin)
            guard screens.allSatisfy({ !$0.intersects(window.frame) }) else {
                window.contentView = nil
                window.close()
                throw FixtureError.visible
            }
            window.orderBack(nil)
            guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow,
                  screens.allSatisfy({ !$0.intersects(window.frame) }) else {
                close()
                throw FixtureError.visible
            }
        }
        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private enum FixtureError: Error { case visible }

    /// Triggers only the real mounted configuration for the current presentation revision.
    private func activate(_ host: Mount, capture: Capture,
                          key: (UInt64) -> ModelPickerFixtureControl) async throws {
        try await wait("current mounted control", host) {
            capture.revision.flatMap { capture.buttons[key($0)] } != nil
        }
        let revision = try #require(capture.revision)
        let captured = capture.buttons.removeValue(forKey: key(revision))
        let configuration = try #require(captured)
        configuration.trigger()
    }

    private func wait(_ phase: String, _ host: Mount, details: () -> String = { "" },
                      until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            host.window.contentView?.layoutSubtreeIfNeeded()
            host.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            if predicate() { return }
        } while ContinuousClock.now < deadline
        let explanation = phase + "; " + details()
        try #require(predicate(), Comment(rawValue: explanation))
    }
}
