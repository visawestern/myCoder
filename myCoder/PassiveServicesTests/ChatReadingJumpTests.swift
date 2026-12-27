import Foundation
import Testing
@testable import MyCoderServices

@Suite
struct ChatReadingJumpTests {
    private let visit = UUID()
    private let workspace = UUID()
    private let project = UUID()
    private let native = NSObject()
    private let binding = UUID()

    private var document: ChatScrollTracking.ReadingDocument {
        .init(binding: binding, document: ObjectIdentifier(native))
    }

    private func context(input: UInt64 = 0, selection: UInt64 = 0, visit: UUID? = nil,
                         workspace: UUID? = nil, project: UUID? = nil,
                         chat: UInt64 = 0, attached: Bool = true) -> ChatScrollTracking.ReadingContext {
        .init(visit: visit ?? self.visit, selection: selection, workspace: workspace ?? self.workspace,
              projectOwner: project ?? self.project, chatOwner: chat, inputVersion: input,
              document: attached ? document : nil)
    }

    @Test func noFocusBeforeNativeReadinessAndNoRetryAcrossActualOwnerOrInputChange() throws {
        let tracking = ChatScrollTracking(), mount = UUID()
        tracking.enterReadingMount(mount)
        #expect(tracking.beginReadingJump(context: context()) == nil)
        #expect(!tracking.observeReadingDocument(document, mount: UUID()))
        #expect(tracking.observeReadingDocument(document, mount: mount))
        #expect(!tracking.observeReadingDocument(document, mount: mount))
        #expect(tracking.beginReadingJump(context: context(attached: false)) == nil)
        let original = try #require(tracking.beginReadingJump(context: context()))
        #expect(tracking.ownsReadingJump(original, context: context()))
        #expect(!tracking.ownsReadingJump(original, context: context(input: 1)))
        #expect(tracking.ownsReadingVisit(original, context: context(input: 1)))
        #expect(!tracking.ownsReadingJump(original, context: context(selection: 2)))
        #expect(!tracking.ownsReadingJump(original, context: context(visit: UUID())))
        #expect(!tracking.ownsReadingJump(original, context: context(workspace: UUID())))
        #expect(!tracking.ownsReadingJump(original, context: context(project: UUID())))
        #expect(!tracking.ownsReadingJump(original, context: context(chat: 2)))
        #expect(!tracking.ownsReadingVisit(original, context: context(chat: 2)))
    }

    @Test func newestJumpAndRealMountOwnTheOnlyRetry() throws {
        let tracking = ChatScrollTracking()
        let first = UUID(), second = UUID()
        tracking.enterReadingMount(first)
        #expect(tracking.observeReadingDocument(document, mount: first))
        let before = try #require(tracking.beginReadingJump(context: context()))
        tracking.enterReadingMount(first)
        #expect(tracking.ownsReadingJump(before, context: context()))
        let replacement = try #require(tracking.beginReadingJump(context: context()))
        #expect(!tracking.ownsReadingJump(before, context: context()))
        #expect(tracking.ownsReadingJump(replacement, context: context()))
        tracking.enterReadingMount(second)
        #expect(!tracking.ownsReadingJump(replacement, context: context()))
        #expect(tracking.observeReadingDocument(document, mount: second))
        let mounted = try #require(tracking.beginReadingJump(context: context()))
        tracking.leaveReadingMount(first)
        #expect(tracking.ownsReadingJump(mounted, context: context()))
        tracking.cancelReadingJump()
        #expect(!tracking.ownsReadingJump(mounted, context: context()))
        let departing = try #require(tracking.beginReadingJump(context: context()))
        tracking.leaveReadingMount(second)
        #expect(!tracking.ownsReadingJump(departing, context: context()))
    }

    @Test func deferredFocusCannotRecaptureInputOrRetireASuccessor() {
        let tracking = ChatScrollTracking(), mount = UUID(), waiting = UUID(), next = UUID()
        tracking.enterReadingMount(mount)
        #expect(tracking.observeReadingDocument(document, mount: mount))
        #expect(tracking.admitFocusIntent(waiting, context: context()))
        #expect(tracking.admitFocusIntent(waiting, context: context()))
        #expect(!tracking.admitFocusIntent(waiting, context: context(input: 1)))
        #expect(!tracking.hasFocusIntent(waiting, context: context(input: 1)))
        #expect(tracking.admitFocusIntent(next, context: context(input: 1)))
        tracking.retireFocusIntent(waiting)
        #expect(tracking.hasFocusIntent(next, context: context(input: 1)))
        tracking.retireFocusIntent(next)
        #expect(!tracking.hasFocusIntent(next))
    }

    @Test func olderFocusReadCleanupCannotRetireANewerRequestOrSameTokenAttempt() throws {
        let tracking = ChatScrollTracking(), mount = UUID(), request = UUID()
        tracking.enterReadingMount(mount)
        #expect(tracking.observeReadingDocument(document, mount: mount))
        let jump = try #require(tracking.beginReadingJump(context: context()))
        let old = tracking.beginFocusRead(request: request, jump: jump)
        let sameTokenNewSeek = tracking.beginFocusRead(request: request, jump: jump)
        let newest = tracking.beginFocusRead(request: UUID(), jump: jump)
        #expect(!tracking.finishFocusRead(old))
        #expect(!tracking.finishFocusRead(sameTokenNewSeek))
        #expect(tracking.focusRead == newest)
        #expect(tracking.finishFocusRead(newest))
        #expect(tracking.focusRead == nil)
    }
}
