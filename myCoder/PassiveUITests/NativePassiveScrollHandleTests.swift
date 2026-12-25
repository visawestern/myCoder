import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices

/// Two actual hidden/non-key native readers. No shared diagnostic action,
/// external input, active work, account, or user data is involved.
@MainActor
private final class PassiveHandleFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class PassiveHandleFixtureDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class PassiveHandleReaderFixture {
    struct Reader {
        let mountID: UUID
        let probe: ChatScrollProbeView
    }

    let sceneID: UUID
    let handle: PassiveChatScrollHandle
    let owner = NSObject()
    let window: NSWindow
    let scroll: NSScrollView
    let document: NSView
    var readers: [Reader] = []
    var anchors: [UUID: Int] = [:]
    var sampleCount = 0

    init(windowX: CGFloat) {
        let id = UUID()
        sceneID = id
        handle = .scene(ownerID: id)
        window = PassiveHandleFixtureWindow(
            contentRect: .init(x: windowX, y: -20_000, width: 320, height: 180),
            styleMask: [.borderless], backing: .buffered, defer: false)
        scroll = NSScrollView(frame: .init(x: 0, y: 0, width: 320, height: 180))
        document = PassiveHandleFixtureDocument(frame: .init(x: 0, y: 0, width: 320, height: 1000))
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        scroll.documentView = document
        window.contentView = scroll
        window.setFrameOrigin(.init(x: windowX, y: -20_000))
        window.orderBack(nil)
        scroll.layoutSubtreeIfNeeded()
    }

    func callbacks(for id: UUID) -> ChatScrollPresentationCallbacks {
        .init(sceneID: sceneID, owner: owner, mountID: id, handle: handle,
              anchorJumper: { [weak self] _, _ in self?.anchors[id, default: 0] += 1 },
              onScroll: { [weak self] _ in self?.sampleCount += 1 }, onGeometryChange: {})
    }

    func mount() -> Reader {
        let reader = Reader(mountID: UUID(), probe: ChatScrollProbeView())
        readers.append(reader)
        reader.probe.configure(callbacks(for: reader.mountID))
        document.addSubview(reader.probe)
        handle.activatePresentation(owner: owner, mountID: reader.mountID)
        return reader
    }

    func close() {
        for reader in readers {
            handle.deactivatePresentation(owner: owner, mountID: reader.mountID)
            reader.probe.invalidate()
            reader.probe.removeFromSuperview()
        }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    private func waitForPassiveHandleReceipt(_ handle: PassiveChatScrollHandle,
                                            readerID: UUID) async throws -> PassiveChatScrollReceipt {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if let receipt = handle.attachmentReceipt(), receipt.mountID == readerID { return receipt }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        let receipt = try #require(handle.attachmentReceipt())
        try #require(receipt.mountID == readerID)
        return receipt
    }

    @Test("Actual local native probes keep passive A/B geometry and opaque reader authority separate from shared")
    func nativePassiveScrollHandleOwnership() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        // Observe the existing process bridge without selecting a native
        // destination, invoking a diagnostic command or modifying its state.
        let shared = ChatScrollBridge.shared
        let originalSharedScroll = shared.scrollView
        let originalSharedEpoch = shared.bindingEpoch
        let originalSharedSamples = shared.samples.count
        let originalSharedObserver = shared.notificationSink
        let originalSharedInput = shared.userScrollInputVersion
        let a = PassiveHandleReaderFixture(windowX: -20_000)
        let b = PassiveHandleReaderFixture(windowX: -19_600)
        defer { a.close(); b.close() }
        let aBridge = try #require(a.handle.nativeBridge)
        let bBridge = try #require(b.handle.nativeBridge)
        let firstA = a.mount()
        let receiptA1 = try await waitForPassiveHandleReceipt(a.handle, readerID: firstA.mountID)
        let readerB = b.mount()
        let receiptB = try await waitForPassiveHandleReceipt(b.handle, readerID: readerB.mountID)
        #expect(shared.scrollView === originalSharedScroll)
        #expect(shared.bindingEpoch == originalSharedEpoch)
        #expect(shared.notificationSink === originalSharedObserver)
        #expect(aBridge.notificationSink != nil)
        #expect(bBridge.notificationSink != nil)
        #expect(a.handle.acceptsCurrent(receiptA1))
        #expect(b.handle.acceptsCurrent(receiptB))
        #expect(aBridge.resolvedScrollView() === a.scroll)
        #expect(bBridge.resolvedScrollView() === b.scroll)
        let mappingA = try #require(ChatScrollPrependMapping(scrollView: a.scroll))
        let mappingB = try #require(ChatScrollPrependMapping(scrollView: b.scroll))
        #expect(a.handle.acceptsCurrent(receiptA1, expectedMapping: mappingA))
        #expect(!a.handle.acceptsCurrent(receiptA1, expectedMapping: mappingB))

        // The existing actual A probe can refresh, but B's owner and the
        // process shared bridge remain independent.
        firstA.probe.configure(a.callbacks(for: firstA.mountID))
        #expect(a.handle.acceptsCurrent(receiptA1))
        #expect(b.handle.acceptsCurrent(receiptB))
        aBridge.anchorJumper?("synthetic", .top)
        #expect(a.anchors[firstA.mountID] == 1)
        #expect(b.anchors[readerB.mountID] == nil)
        let bVersion = bBridge.userScrollInputVersion
        a.handle.noteUserScrollIntent()
        #expect(a.handle.isUserScrolling())
        #expect(!b.handle.isUserScrolling())
        #expect(bBridge.userScrollInputVersion == bVersion)
        #expect(shared.userScrollInputVersion == originalSharedInput)
        let localSamples = aBridge.samples.count
        let peerSamples = bBridge.samples.count
        let clip = a.scroll.contentView
        let before = clip.bounds.origin
        let target = before.y >= 20 ? before.y - 20 : before.y + 20
        clip.scroll(to: .init(x: before.x, y: target))
        a.scroll.reflectScrolledClipView(clip)
        try #require(abs(clip.bounds.origin.y - before.y) >= 1)
        let deadline = ContinuousClock.now + .seconds(2)
        while aBridge.samples.count == localSamples && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(aBridge.samples.count > localSamples)
        #expect(bBridge.samples.count == peerSamples)
        #expect(shared.samples.count == originalSharedSamples)
        #expect(shared.bindingEpoch == originalSharedEpoch)

        // New actual reader in A on the same physical native scroll. Its
        // previous receipt/teardown cannot touch the successor or B.
        let secondA = a.mount()
        let receiptA2 = try await waitForPassiveHandleReceipt(a.handle, readerID: secondA.mountID)
        #expect(!a.handle.acceptsCurrent(receiptA1))
        #expect(a.handle.acceptsCurrent(receiptA2))
        #expect(b.handle.acceptsCurrent(receiptB))
        a.handle.deactivatePresentation(owner: a.owner, mountID: firstA.mountID)
        firstA.probe.invalidate()
        firstA.probe.removeFromSuperview()
        #expect(a.handle.acceptsCurrent(receiptA2))
        aBridge.anchorJumper?("synthetic", .top)
        #expect(a.anchors[firstA.mountID] == 1)
        #expect(a.anchors[secondA.mountID] == 1)
        #expect(b.anchors[readerB.mountID] == nil)

        // Missing/mismatched actual scope never becomes a shared probe.
        let unavailable = PassiveChatScrollHandle.unavailable()
        let absentProbe = ChatScrollProbeView()
        let absent = UUID()
        absentProbe.configure(.init(sceneID: a.sceneID, owner: a.owner, mountID: absent,
            handle: unavailable, anchorJumper: { _, _ in }, onScroll: { _ in }, onGeometryChange: {}))
        a.document.addSubview(absentProbe)
        defer { absentProbe.invalidate(); absentProbe.removeFromSuperview() }
        try await Task.sleep(for: .milliseconds(260))
        #expect(unavailable.attachmentReceipt() == nil)
        #expect(!unavailable.acceptsCurrent(nil))
        #expect(a.handle.acceptsCurrent(receiptA2))
        #expect(b.handle.acceptsCurrent(receiptB))
        #expect(shared.scrollView === originalSharedScroll)
        #expect(shared.bindingEpoch == originalSharedEpoch)
        #expect(shared.notificationSink === originalSharedObserver)
        #expect(shared.userScrollInputVersion == originalSharedInput)
    }
}
