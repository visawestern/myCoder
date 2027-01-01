import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class NativeSharedNotificationOwner {
    var presented = false
    let outsideOwner: NotificationOutsideClickOwner
    init(outsideOwner: NotificationOutsideClickOwner) { self.outsideOwner = outsideOwner }
}


/// Two real production bell/sheet/row presentations with one memory-only
/// service owner. The hosts mount explicit bindings, not actual popovers:
/// app-local mouse events exercise the actual mounted outside monitor;
/// no physical OS click, outside-app behavior, secondary scene or AX is claimed.
@MainActor
@Suite("Mounted shared notification badge and read lifecycle", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_NOTIFICATION_SHARED"] == "1"))
struct NativeSharedNotificationPresentationTests {
    private let bell = "notifications.bell"
    private let badge = "notifications.badge"
    private let sheet = "notifications.sheet.title"
    private let close = "notifications.sheet.close"

    @MainActor
    private final class Receipts {
        final class Entry {
            weak var marker: NSView?
            let configuration: PrimitiveButtonStyleConfiguration?
            let text: String?
            init(marker: NSView, configuration: PrimitiveButtonStyleConfiguration?, text: String?) {
                self.marker = marker; self.configuration = configuration; self.text = text
            }
        }
        private var entries: [String: Entry] = [:]
        var port: MountedControlReceiptPort {
            MountedControlReceiptPort { [weak self] id, marker, configuration, text in
                self?.entries[id] = Entry(marker: marker, configuration: configuration, text: text)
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

    @MainActor
    private final class NativeWitness: NSObject {
        weak var button: NSButton?
        var presses = 0
        @objc func pressed(_ sender: NSButton) { presses += 1 }
    }

    @MainActor
    private struct NativePositive: NSViewRepresentable {
        let witness: NativeWitness
        func makeNSView(context: Context) -> NSButton {
            let button = NSButton(title: "Native notification QA", target: witness, action: #selector(NativeWitness.pressed(_:)))
            witness.button = button
            return button
        }
        func updateNSView(_ nsView: NSButton, context: Context) { witness.button = nsView }
    }

    @MainActor
    private struct Mounted: View {
        let owner: NativeSharedNotificationOwner
        let service: NotificationService
        let receipts: Receipts
        let witness: NativeWitness
        var body: some View {
            @Bindable var presentation = owner
            VStack(alignment: .leading, spacing: 10) {
                NativePositive(witness: witness).frame(width: 180, height: 26)
                NotificationBellButton(service: service, isPresented: $presentation.presented, controlReceipt: receipts.port)
                if owner.presented {
                    NotificationsSheetContent(service: service, isPresented: $presentation.presented,
                                              outsideOwner: owner.outsideOwner, controlReceipt: receipts.port) { notification in
                        NotificationRowContent(notification: notification, markRead: { service.markAsRead(notification.id) },
                                               route: { _ in Issue.record("No action is expected in this fixture") },
                                               controlReceipt: receipts.port)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.interfaceFontScale, 1)
            .environment(\.colorScheme, .dark)
        }
    }

    private final class OffscreenWindow: NSWindow {
        private(set) var witnessedEvents: [Int] = []
        override func sendEvent(_ event: NSEvent) {
            // The actual app-local monitor runs before this native target.
            // Consume only the fixture's exact synthetic event here; no global input or other UI is invoked.
            if event.type == .leftMouseDown && (910_001...910_008).contains(event.eventNumber) {
                witnessedEvents.append(event.eventNumber)
            } else {
                super.sendEvent(event)
            }
        }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private struct Fixture {
        let owner: NativeSharedNotificationOwner
        let receipts: Receipts
        let witness: NativeWitness
        let window: OffscreenWindow

        static func create(service: NotificationService, index: CGFloat,
                           outsideOwner: NotificationOutsideClickOwner) throws -> Fixture {
            let owner = NativeSharedNotificationOwner(outsideOwner: outsideOwner)
            let receipts = Receipts(), witness = NativeWitness()
            let host = NSHostingView(rootView: Mounted(owner: owner, service: service, receipts: receipts, witness: witness))
            let frame = NSRect(x: -22000 + 520 * index, y: -22000, width: 480, height: 540)
            let window = OffscreenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.alphaValue = 0
            window.contentView = host
            window.setFrame(frame, display: false)
            window.orderBack(nil)
            guard !window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0
                    && NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
                window.orderOut(nil); window.contentView = nil; window.close()
                throw FixtureFailure.unsafeWindow
            }
            return Fixture(owner: owner, receipts: receipts, witness: witness, window: window)
        }

        func close() { window.orderOut(nil); window.contentView = nil; window.close() }
        func layout() { window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
        func has(_ id: String) -> Bool { receipts.mounted(id, in: window) != nil }
        func text(_ id: String) -> String? { receipts.mounted(id, in: window)?.text }
    }

    private enum FixtureFailure: Error { case unsafeWindow }

    @Test("Opening either actual bell reads the same service and closing restores later unread badges")
    func twoViewsShareReadAndCloseBinding() async throws {
        try requireExactTestProcess()
        Color.mimo.setTheme(.dark)
        try #require(Color.mimo.appThemeNow == .dark)
        _ = NSApplication.shared
        let service = NotificationService()
        service.add(AppNotification(id: "initial-a", title: "QA first", message: "Initially unread"))
        service.add(AppNotification(id: "initial-b", title: "QA second", message: "Initially unread"))
        try #require(service.unreadCount == 2)
        let outsideOwner = NotificationOutsideClickOwner()
        let first = try Fixture.create(service: service, index: 0, outsideOwner: outsideOwner)
        defer { first.close() }
        let second = try Fixture.create(service: service, index: 1, outsideOwner: outsideOwner)
        defer { second.close() }
        let views = [first, second]
        try await wait(views, "Both native positive controls and actual bells/badges must mount") {
            views.allSatisfy { $0.witness.button?.window === $0.window && $0.has(bell)
                && $0.text(badge) == "2" && !$0.has(sheet) }
        }
        for view in views {
            let positive = try #require(view.witness.button)
            try #require(positive.window === view.window && positive.isEnabled)
            let selector = try #require(positive.action)
            try #require(NSApplication.shared.sendAction(selector, to: positive.target, from: positive))
            #expect(view.witness.presses == 1)
        }
        try await press(bell, in: first, all: views)
        try await wait(views, "Opening first real bell did not mount the sheet/read both views") {
            first.owner.presented && !second.owner.presented && first.has(sheet) && first.has(close)
                && first.text("notifications.row.initial-a") == "QA first"
                && first.text("notifications.row.initial-b") == "QA second"
                && !first.has(badge) && !second.has(badge) && !second.has(sheet) && service.unreadCount == 0
                && outsideOwner.isMounted(in: first.window)
        }
        try localMouseDown(in: first.window, number: 910_001)
        #expect(first.owner.presented && outsideOwner.isMounted(in: first.window))
        let firstRead = try #require(service.notifications.first(where: { $0.id == "initial-a" })?.readAt)
        let secondRead = try #require(service.notifications.first(where: { $0.id == "initial-b" })?.readAt)
        let allRead = service.notifications.allSatisfy { $0.isRead }
        #expect(allRead)

        service.add(AppNotification(id: "during", title: "QA during", message: "Arrived while open"))
        try await wait(views, "Open actual sheet did not read later delivery") {
            service.unreadCount == 0 && first.text("notifications.row.during") == "QA during"
                && !first.has(badge) && !second.has(badge)
        }
        #expect(service.notifications.first(where: { $0.id == "during" })?.readAt != nil)
        #expect(service.notifications.first(where: { $0.id == "initial-a" })?.readAt == firstRead)

        try await press(close, in: first, all: views)
        try await wait(views, "Actual close control did not clear its host binding") {
            !first.owner.presented && !first.has(sheet) && !first.has(close)
                && !second.owner.presented && !second.has(sheet)
                && !outsideOwner.isMounted(in: first.window)
        }
        service.add(AppNotification(id: "after", title: "QA after", message: "Arrived while both closed"))
        try await wait(views, "Later unread notification did not appear in both actual badges") {
            service.unreadCount == 1 && first.text(badge) == "1" && second.text(badge) == "1"
                && !first.has(sheet) && !second.has(sheet)
        }
        #expect(service.notifications.first(where: { $0.id == "after" })?.readAt == nil)

        try await press(bell, in: second, all: views)
        try await wait(views, "Opening second real bell did not read the shared later event") {
            second.owner.presented && !first.owner.presented && second.has(sheet) && second.has(close)
                && second.text("notifications.row.after") == "QA after" && !first.has(sheet)
                && !first.has(badge) && !second.has(badge) && service.unreadCount == 0
                && outsideOwner.isMounted(in: second.window)
        }
        try localMouseDown(in: second.window, number: 910_002)
        #expect(second.owner.presented && outsideOwner.isMounted(in: second.window))
        #expect(service.notifications.first(where: { $0.id == "after" })?.readAt != nil)
        #expect(service.notifications.first(where: { $0.id == "initial-a" })?.readAt == firstRead)
        #expect(service.notifications.first(where: { $0.id == "initial-b" })?.readAt == secondRead)
        try localMouseDown(in: first.window, number: 910_003)
        try await wait(views, "Actual app-local outside event did not dismiss second sheet") {
            views.allSatisfy { !$0.owner.presented && !$0.has(sheet) && !$0.has(close) && !$0.has(badge) }
                && !outsideOwner.isMounted(in: second.window)
        }

        // Deliberately overlap two fixture mounts with the same host owner:
        // the successor claims the visit while the retired attachment remains
        // physically mounted. An inside event for the successor must not be
        // interpreted as an outside event by the old monitor.
        try await press(bell, in: first, all: views)
        try await wait(views, "First remount did not claim a fresh visit") {
            first.owner.presented && first.has(sheet) && outsideOwner.isMounted(in: first.window)
        }
        try await press(bell, in: second, all: views)
        try await wait(views, "Successor did not replace the prior mounted visit") {
            first.owner.presented && second.owner.presented && first.has(sheet) && second.has(sheet)
                && !outsideOwner.isMounted(in: first.window) && outsideOwner.isMounted(in: second.window)
        }
        try localMouseDown(in: second.window, number: 910_004)
        #expect(first.owner.presented && second.owner.presented)
        #expect(outsideOwner.isMounted(in: second.window))
        try localMouseDown(in: first.window, number: 910_005)
        try await wait(views, "Outside event did not dismiss only the successor") {
            first.owner.presented && first.has(sheet) && !second.owner.presented && !second.has(sheet)
        }
        try await press(close, in: first, all: views)
        try await wait(views, "Retired presentation's own close control did not remove its sheet") {
            views.allSatisfy { !$0.owner.presented && !$0.has(sheet) && !$0.has(close) }
        }
        #expect(views.allSatisfy { !$0.window.isKeyWindow && !$0.window.isMainWindow && $0.window.alphaValue == 0 })
    }

    /// Dispatch to this test process's exact transparent native window. No
    /// posted CGEvent, global pointer, activation or physical OS click is used.
    private func localMouseDown(in target: OffscreenWindow, number: Int) throws {
        try #require(target.windowNumber > 0 && target.alphaValue == 0 && !target.isKeyWindow)
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 4, y: 4),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
            context: nil, eventNumber: number, clickCount: 1, pressure: 1))
        try #require(event.window === target)
        NSApplication.shared.sendEvent(event)
        try #require(target.witnessedEvents.last == number, "AppKit did not deliver the exact local event unchanged")
    }

    private func wait(_ views: [Fixture], _ message: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            for view in views { view.layout() }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(condition(), Comment(rawValue: message))
    }

    private func press(_ id: String, in view: Fixture, all: [Fixture]) async throws {
        try await wait(all, "Actual mounted primitive configuration missing: \(id)") {
            view.receipts.mounted(id, in: view.window)?.configuration != nil
        }
        let configuration = try #require(view.receipts.mounted(id, in: view.window)?.configuration)
        configuration.trigger()
    }

    /// Palette injection is process-local and only under the exact opt-in
    /// filter. No preferences suite, home, DB or AppState is constructed.
    private func requireExactTestProcess() throws {
        let env = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && env["MIMO_TEST_MODE"] == "1")
        try #require(env["MYCODER_SCOPED_TEST_TARGET"] == "MyCoderPassiveUITests")
        try #require(env["MYCODER_LIVE_TESTS"] == "0" && env["MIMO_LIVE_TESTS"] == "0")
        _ = try #require(AppLog.scopedTestLogDestination)
        let arguments = CommandLine.arguments
        let filters = arguments.enumerated().compactMap { index, argument -> String? in
            if argument == "--filter", index + 1 < arguments.count { return arguments[index + 1] }
            if argument.hasPrefix("--filter=") { return String(argument.dropFirst("--filter=".count)) }
            return nil
        }
        try #require(filters == ["NativeSharedNotificationPresentationTests/twoViewsShareReadAndCloseBinding"])
    }
}
