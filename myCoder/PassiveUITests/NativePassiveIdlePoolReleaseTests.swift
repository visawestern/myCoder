import AppKit
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Native view hierarchy and live scene authorization, not a timer or full
/// chat-window proof. The real caller must establish acknowledged hidden IDs.
@MainActor
@Suite("Passive idle pool release authority")
struct NativePassiveIdlePoolReleaseTests {
    private typealias Owner = ChatTurnDisplayPolicy.Owner

    private final class WeakView {
        weak var reference: PathClickTextView?
        // Pass only a Boolean to Swift Testing, not a retaining view snapshot.
        var isAlive: Bool { reference != nil }
    }

    private var key: MarkdownAttributedStringBuilder.RenderKey {
        .init(text: "fictional equal idle pool render key", fontSize: 14, textColorRGBA: 0xFFFFFFFF,
              isLight: false, lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
              codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
    }

    @Test("Post-ack release only removes detached exact live owner rows; a later detach needs a fresh cutoff")
    func exactLiveReleaseAndLateDetach() {
        let pool = RenderedTextViewPool()
        let firstLease = pool.createSceneLease(), secondLease = pool.createSceneLease()
        let firstAuth = firstLease.returnAuthorization, secondAuth = secondLease.returnAuthorization
        let first = Owner(windowID: firstLease.ownerID, chatID: "synthetic", displayGeneration: UUID())
        let stale = Owner(windowID: firstLease.ownerID, chatID: first.chatID, displayGeneration: UUID())
        let second = Owner(windowID: secondLease.ownerID, chatID: first.chatID, displayGeneration: UUID())
        let hidden = PassiveTextPoolRowReceipt(display: first, messageID: "old")
        let protected = PassiveTextPoolRowReceipt(display: first, messageID: "keep")
        let staleRow = PassiveTextPoolRowReceipt(display: stale, messageID: "old")
        let otherRow = PassiveTextPoolRowReceipt(display: second, messageID: "old")
        let cutoff = ContinuousClock.now
        let later = cutoff.advanced(by: .seconds(1))
        let renderKey = key

        pool.enqueue(PathClickTextView(), key: renderKey, authorization: firstAuth,
                     returnedAt: cutoff, rowReceipt: hidden)
        pool.enqueue(PathClickTextView(), key: renderKey, authorization: firstAuth,
                     returnedAt: cutoff, rowReceipt: protected)
        pool.enqueue(PathClickTextView(), key: renderKey, authorization: firstAuth,
                     returnedAt: cutoff, rowReceipt: staleRow)
        pool.enqueue(PathClickTextView(), key: renderKey, authorization: secondAuth,
                     returnedAt: cutoff, rowReceipt: otherRow)

        let late = PathClickTextView()
        let nativeHost = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        nativeHost.addSubview(late)
        // Even an exact authorized row must not be pooled while attached.
        pool.enqueue(late, key: renderKey, authorization: firstAuth, returnedAt: cutoff, rowReceipt: hidden)
        #expect(pool.occupancy(receipt: hidden) == 1)
        let foreign = pool.releaseDetached(display: first, authorizedMessageIDs: [hidden.messageID],
                                            returnedAtOrBefore: cutoff, authorization: secondAuth)
        #expect(foreign == 0)
        let removed = pool.releaseDetached(display: first, authorizedMessageIDs: [hidden.messageID],
                                           returnedAtOrBefore: cutoff, authorization: firstAuth)
        #expect(removed == 1)
        #expect(late.superview === nativeHost)
        #expect(pool.occupancy(receipt: hidden) == 0)

        // Simulate a native representable dismantled after the acknowledged
        // frame publication. Earlier release cannot delete a later return.
        late.removeFromSuperview()
        pool.enqueue(late, key: renderKey, authorization: firstAuth, returnedAt: later, rowReceipt: hidden)
        #expect(pool.occupancy(receipt: hidden) == 1)
        let tooOld = pool.releaseDetached(display: first, authorizedMessageIDs: [hidden.messageID],
                                          returnedAtOrBefore: cutoff, authorization: firstAuth)
        #expect(tooOld == 0)
        let repeated = pool.releaseDetached(display: first, authorizedMessageIDs: [hidden.messageID],
                                            returnedAtOrBefore: later, authorization: firstAuth)
        #expect(repeated == 1)
        #expect(pool.occupancy(receipt: hidden) == 0)
        #expect(pool.occupancy(receipt: protected) == 1)
        #expect(pool.occupancy(receipt: staleRow) == 1)
        #expect(pool.occupancy(receipt: otherRow) == 1)
        #expect(pool.occupancy.views == 3)
        withExtendedLifetime((firstLease, secondLease)) {}
    }

    @Test("A foreign pool or expired scene authorization cannot release matching-looking detached rows")
    func wrongPoolAndExpiredLease() throws {
        let pool = RenderedTextViewPool(), foreignPool = RenderedTextViewPool()
        var scene: PassiveTextPoolSceneLease? = pool.createSceneLease()
        let authorization = try #require(scene?.returnAuthorization)
        let display = Owner(windowID: authorization.ownerID, chatID: "synthetic", displayGeneration: UUID())
        let receipt = PassiveTextPoolRowReceipt(display: display, messageID: "old")
        let cutoff = ContinuousClock.now
        let renderKey = key

        // Legacy owner-only entries deliberately have no scene lifetime
        // authority. They let the test distinguish rejection from an empty pool.
        foreignPool.enqueue(PathClickTextView(), key: renderKey, owner: display.windowID,
                            returnedAt: cutoff, rowReceipt: receipt)
        let wrongPool = foreignPool.releaseDetached(display: display, authorizedMessageIDs: [receipt.messageID],
                                                    returnedAtOrBefore: cutoff, authorization: authorization)
        #expect(wrongPool == 0)
        #expect(foreignPool.occupancy(receipt: receipt) == 1)
        pool.enqueue(PathClickTextView(), key: renderKey, owner: display.windowID,
                     returnedAt: cutoff, rowReceipt: receipt)
        scene = nil
        let expired = pool.releaseDetached(display: display, authorizedMessageIDs: [receipt.messageID],
                                          returnedAtOrBefore: cutoff, authorization: authorization)
        #expect(expired == 0)
        #expect(pool.occupancy(receipt: receipt) == 1)
    }

    @Test("Exact UTF-8 authorization rejects same-generation chat and row aliases")
    func byteExactIdentityAliases() {
        let pool = RenderedTextViewPool()
        let lease = pool.createSceneLease()
        let authorization = lease.returnAuthorization
        let generation = UUID()
        let canonical = "\u{00E9}", decomposed = "\u{0065}\u{0301}"
        #expect(canonical == decomposed)
        #expect(!canonical.utf8.elementsEqual(decomposed.utf8))
        let display = Owner(windowID: lease.ownerID, chatID: "chat-" + decomposed, displayGeneration: generation)
        let aliasDisplay = Owner(windowID: lease.ownerID, chatID: "chat-" + canonical, displayGeneration: generation)
        let exact = PassiveTextPoolRowReceipt(display: display, messageID: "row-" + decomposed)
        let staleRow = PassiveTextPoolRowReceipt(display: display, messageID: "row-" + canonical)
        let staleChat = PassiveTextPoolRowReceipt(display: aliasDisplay, messageID: exact.messageID)
        #expect(exact != staleRow && exact != staleChat)
        let cutoff = ContinuousClock.now
        for receipt in [exact, staleRow, staleChat] {
            pool.enqueue(PathClickTextView(), key: key, authorization: authorization,
                         returnedAt: cutoff, rowReceipt: receipt)
        }
        #expect(pool.occupancy.views == 3)
        #expect(pool.occupancy(receipt: exact) == 1)
        let removed = pool.releaseDetached(display: display, authorizedMessageIDs: [exact.messageID],
                                           returnedAtOrBefore: cutoff, authorization: authorization)
        #expect(removed == 1)
        #expect(pool.occupancy(receipt: exact) == 0)
        #expect(pool.occupancy(receipt: staleRow) == 1)
        #expect(pool.occupancy(receipt: staleChat) == 1)
        #expect(pool.occupancy.views == 2)
        withExtendedLifetime(lease) {}
    }

    @Test("Injected 299/300 deadline plus structural mapping reduces the synthetic detached pool from four to two")
    func deadlineMappedPoolAccounting() async throws {
        let pool = RenderedTextViewPool()
        let lease = pool.createSceneLease(), otherLease = pool.createSceneLease()
        let authorization = lease.returnAuthorization, otherAuthorization = otherLease.returnAuthorization
        let display = Owner(windowID: lease.ownerID, chatID: "synthetic-mapped-idle", displayGeneration: UUID())
        let other = Owner(windowID: otherLease.ownerID, chatID: display.chatID, displayGeneration: UUID())
        let raw = (0..<12).flatMap { i in
            [Message(id: "u\(i)", role: .user, content: "Fictional question", isFinished: true),
             Message(id: "a\(i)", role: .assistant, content: "Fictional answer", isFinished: true)]
        }
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let ids = canonical.messages.map(\.id)
        let baseline = Array(ids.prefix(4))
        #expect(baseline == ["u0", "a0", "u1", "a1"])
        let initialEvidence = PassiveChatPresentationWindow.Evidence(
            owner: display, canonicalDisplayIDs: ids, retainedDisplayIDs: Array(ids.dropFirst(4)),
            protectedDisplayIDs: [], exactStoredSuffixConfirmed: true, confirmedBottom: true,
            searchingOrSeeking: false)
        var window = PassiveChatPresentationWindow(canonical: canonical, evidence: initialEvidence)
        guard case .reveal(let plan) = window.planExplicitTarget("u0", owner: display, revision: window.revision) else {
            Issue.record("Expected a synthetic whole-group reveal")
            return
        }
        let didReveal = window.commit(plan)
        #expect(didReveal)
        #expect(window.presentedIDs == ids)
        let eligible = try #require(window.earlierRevealedGroupAnchors(baselineHiddenIDs: baseline))
        // Fictional viewport input for the production group mapping. This
        // does not claim an actual visible ordinary chat or native scroll.
        let observed = try #require(window.visibleEarlierGroupAnchors(
            baselineHiddenIDs: baseline, actualVisibleIDs: ["a0"]))
        #expect(observed == ["u0"])
        #expect(eligible == ["u0", "u1"])

        let first = PassiveTextPoolRowReceipt(display: display, messageID: "u0")
        let answer = PassiveTextPoolRowReceipt(display: display, messageID: "a0")
        let retained = PassiveTextPoolRowReceipt(display: display, messageID: "u1")
        let foreign = PassiveTextPoolRowReceipt(display: other, messageID: "u0")
        let start = ContinuousClock.now
        let renderKey = key
        let firstView = WeakView(), answerView = WeakView()
        let retainedView = WeakView(), foreignView = WeakView(), unpooledControl = WeakView()
        autoreleasepool {
            let control = PathClickTextView()
            unpooledControl.reference = control
            for (row, box) in [(first, firstView), (answer, answerView), (retained, retainedView)] {
                let view = PathClickTextView()
                box.reference = view
                pool.enqueue(view, key: renderKey, authorization: authorization,
                             returnedAt: start, rowReceipt: row)
            }
            let view = PathClickTextView()
            foreignView.reference = view
            pool.enqueue(view, key: renderKey, authorization: otherAuthorization,
                         returnedAt: start, rowReceipt: foreign)
        }
        #expect(firstView.isAlive && answerView.isAlive && retainedView.isAlive && foreignView.isAlive)
        let before = pool.occupancy.views
        #expect(before == 4)

        var deadline = PassiveStructuralIdleDeadline()
        let visit = PassiveStructuralIdleDeadline.Visit(owner: display, projectRoot: "/synthetic/mapped-idle",
                                                        sourceRevision: UUID(), attachmentID: UUID())
        let publication = PassiveStructuralIdleDeadline.Publication(
            visit: visit, presentationRevision: window.revision, interactionID: UUID(), presentedIDs: ids)
        deadline.noteEncounter(visit: visit, observedGroupIDs: observed)
        let pending = deadline.beginIdle(publication: publication, eligibleGroupIDs: eligible,
                                         isAtPhysicalBottom: true, now: start)
        let ticket = try #require(pending)
        let early = deadline.take(ticket: ticket, publication: publication, eligibleGroupIDs: eligible,
                                  isAtPhysicalBottom: true, now: start.advanced(by: .seconds(299)))
        #expect(early == nil)
        #expect(pool.occupancy.views == before)
        #expect(firstView.isAlive && answerView.isAlive && retainedView.isAlive && foreignView.isAlive)
        let expired = deadline.take(ticket: ticket, publication: publication, eligibleGroupIDs: eligible,
                                    isAtPhysicalBottom: true, now: start.advanced(by: .seconds(300)))
        let authorized = try #require(expired)
        #expect(authorized == ["u0"])

        // The first earlier group was seen; the intervening unobserved
        // group is now protected too. The existing structural model must
        // emit the exact smaller prefix, not all older displayed IDs.
        let freshEvidence = PassiveChatPresentationWindow.Evidence(
            owner: display, canonicalDisplayIDs: ids, retainedDisplayIDs: Array(ids.dropFirst(2)),
            protectedDisplayIDs: ["u1"], exactStoredSuffixConfirmed: true, confirmedBottom: true,
            searchingOrSeeking: false)
        let rehidden = try #require(window.idleRehideCandidate(
            canonical: canonical, evidence: freshEvidence, baselineHiddenIDs: baseline,
            authorizedGroupIDs: authorized))
        #expect(rehidden.presentedIDs == Array(ids.dropFirst(2)))
        let hiddenIDs = Set(window.presentedIDs.prefix(window.presentedIDs.count - rehidden.presentedIDs.count))
        #expect(hiddenIDs == ["u0", "a0"])
        // Test-only simulation of acknowledged hidden IDs. The production
        // caller independently proves native publication and visibility.
        let released = autoreleasepool {
            pool.releaseDetached(display: display, authorizedMessageIDs: hiddenIDs,
                                 returnedAtOrBefore: ticket.due, authorization: authorization)
        }
        let after = pool.occupancy.views
        #expect(released == 2)
        #expect(after == 2)
        #expect(before - after == released)
        #expect(pool.occupancy(receipt: first) == 0)
        #expect(pool.occupancy(receipt: answer) == 0)
        #expect(pool.occupancy(receipt: retained) == 1)
        #expect(pool.occupancy(receipt: foreign) == 1)
        #expect(ChatFeedRenderLogic.snapshot(from: raw).messages.map(\.id) == ids)
        // Independent unpooled native control and bounded main-actor wait:
        // AppKit can defer actual destruction even after ownership is removed.
        let arcDeadline = ContinuousClock.now + .seconds(4)
        while (firstView.isAlive || answerView.isAlive || unpooledControl.isAlive),
              ContinuousClock.now < arcDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!unpooledControl.isAlive, "A never-pooled native view must also deallocate")
        #expect(!firstView.isAlive && !answerView.isAlive, "Both eligible native views must actually deallocate")
        #expect(retainedView.isAlive && foreignView.isAlive)
        withExtendedLifetime((lease, otherLease)) {}
    }
}
