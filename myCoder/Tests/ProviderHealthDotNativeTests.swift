import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite("7.3 provider dot draws and exposes the latest response", .serialized)
struct ProviderHealthDotNativeTests {
    @Observable
    fileprivate final class Selection {
        var providerID = "fixture-b"
    }

    private struct BadgeFixture: View {
        let selection: Selection
        let showsFallback: Bool

        var body: some View {
            ProviderHealthDot(providerID: selection.providerID,
                              fallbackConnected: showsFallback ? true : nil,
                              language: .russian, size: 24)
                .frame(width: 64, height: 64)
                .background(Color.black)
        }
    }

    @Test("A late quota response stays with its owner until the next success", arguments: [true, false])
    func mountedBadgeFollowsReports(showsFallback: Bool) async throws {
        let database = DatabaseBridge(db: DatabaseManager(inMemory: true))
        let environment = AppEnvironment(internalModelDefaults: TestDefaults("provider-health-badge"),
                                         expectedTaskDatabase: database)
        let store = environment.providerHealth
        let selection = Selection()
        let time = Date()
        let dispatch = ContinuousClock.now
        let a = "fixture-a"
        let b = "fixture-b"
        store.record(ProviderHealthReport(providerID: b, state: .ok, dispatchedAt: dispatch + .seconds(1)))

        // This test can be the first AppKit fixture in the focused SwiftPM run.
        // Initialize its display context without activating the application.
        _ = NSApplication.shared
        let host = NSHostingView(rootView: BadgeFixture(selection: selection, showsFallback: showsFallback)
            .environment(environment))
        let rect = NSRect(x: 0, y: 0, width: 64, height: 64)
        host.frame = rect
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -19000, y: -19000))
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        let limit = ProviderHealthLogic.classify(
            error: DirectChatError.http(status: 429, body: "free_tier_limit [retry-after: 40000]"),
            now: time)
        store.record(ProviderHealthReport(providerID: a, state: limit, dispatchedAt: dispatch))
        try await expectBadge(in: host, prefix: "Работает", isWarning: false)
        selection.providerID = a
        try await expectBadge(in: host, prefix: "Лимит, проверка через ",
                              reference: " (не используется)", isWarning: true)

        // Jump the synthetic input past the local deadline; no timer wait or mock request.
        let expired = ProviderHealthState.limited(until: time.addingTimeInterval(-1),
                                                  claimedReset: time.addingTimeInterval(40_000))
        store.record(ProviderHealthReport(providerID: a, state: expired, dispatchedAt: dispatch + .seconds(2)))
        try await expectBadge(in: host, prefix: "Лимит, ждём нового ответа провайдера",
                              reference: " (не используется)", isWarning: true)
        store.record(ProviderHealthReport(providerID: a, state: .ok, dispatchedAt: dispatch + .seconds(3)))
        try await expectBadge(in: host, prefix: "Работает", isWarning: false)
    }

    /// Checks the native view's semantic label and a pixel inside the actual dot.
    private func expectBadge(in host: NSView, prefix: String,
                             reference: String? = nil, isWarning: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        let matches: (String) -> Bool = { label in
            label.hasPrefix(prefix) && (reference.map { label.contains($0) } ?? true)
        }
        var labels: [String] = []
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            host.window?.displayIfNeeded()
            labels = accessibilityLabels(in: host)
            if labels.contains(where: matches) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(labels.contains(where: matches),
                     "Expected \(prefix); found \(labels)")
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let pixel = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.sRGB))
        // The warning is orange-yellow (red channel dominant); success is green.
        #expect(isWarning ? pixel.redComponent > pixel.greenComponent + 0.15
            : pixel.greenComponent > pixel.redComponent + 0.15)
    }

    /// Walk only the mounted fixture's own AppKit accessibility descendants.
    private func accessibilityLabels(in host: NSView) -> [String] {
        let labelSelector = NSSelectorFromString("accessibilityLabel")
        let childrenSelector = NSSelectorFromString("accessibilityChildren")
        var seen = Set<ObjectIdentifier>()
        var pending: [Any] = [host]
        var labels: [String] = []
        while let element = pending.popLast() {
            guard let object = element as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { continue }
            if let view = object as? NSView { pending.append(contentsOf: view.subviews) }
            if object.responds(to: labelSelector),
               let label = object.perform(labelSelector)?.takeUnretainedValue() as? String {
                labels.append(label)
            }
            if object.responds(to: childrenSelector),
               let children = object.perform(childrenSelector)?.takeUnretainedValue() as? [Any] {
                pending.append(contentsOf: children)
            }
        }
        return labels
    }
}
