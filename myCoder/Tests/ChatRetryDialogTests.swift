import Foundation
import Testing
import MyCoderUI

@Suite("Retry dialog present and dismiss identity")
struct ChatRetryDialogTests {
    @Test("A new retry does not replace the item in the current presentation")
    func preservesTheShownPrompt() throws {
        var dialog = ChatRetryDialog()
        let first = offer("first")
        let second = offer("second")
        dialog.offer(first)
        let presented = try #require(dialog.current)
        dialog.offer(second)
        #expect(dialog.isPresenting(presented.id))
        #expect(!dialog.isPresenting(second.id))
        #expect(dialog.take(matching: presented.id)?.prompt == "first")
        #expect(dialog.take(matching: presented.id) == nil)
        #expect(dialog.current == nil)
    }

    @Test("Old action and dismissal receipts cannot consume another presentation of the same row")
    func staleReceiptDoesNotConsumeNewModal() throws {
        var dialog = ChatRetryDialog()
        let first = offer("first")
        dialog.offer(first)
        let taken = dialog.take(matching: first.id)
        let oldPresentation = try #require(taken)
        let second = offer("second")
        dialog.offer(second)

        #expect(oldPresentation.id.messageID == second.id.messageID)
        #expect(oldPresentation.id != second.id)
        #expect(!dialog.isPresenting(oldPresentation.id))
        #expect(!dialog.isPresenting(nil))
        #expect(dialog.take(matching: oldPresentation.id) == nil)
        #expect(dialog.isPresenting(second.id))
        #expect(dialog.take(matching: second.id)?.prompt == "second")
        #expect(!dialog.isPresenting(second.id))
    }

    @Test("A tap from a prior visit retires the prompt instead of dispatching into the new chat")
    func changedVisitHasNoConsent() {
        let owner = FeedOwner()
        let original = makeVisit(owner: owner)
        var dialog = ChatRetryDialog()
        let request = RetryConfirmation(messageID: "same-source-row", visit: original,
                                        prompt: "shown", files: [], images: [])
        dialog.offer(request)
        let reopened = makeVisit(owner: owner)
        #expect(dialog.confirm(matching: request.id, currentVisit: reopened) == nil)
        #expect(dialog.current == nil)
        let newOffer = RetryConfirmation(messageID: "same-source-row", visit: original,
                                         prompt: "shown", files: [], images: [])
        dialog.offer(newOffer)
        let confirmed = dialog.confirm(matching: newOffer.id, currentVisit: original)
        #expect(confirmed?.prompt == "shown")
    }

    private final class FeedOwner {}

    private func makeVisit(owner: FeedOwner) -> RetryDialogVisit {
        RetryDialogVisit(sessionID: "same-chat", feed: ObjectIdentifier(owner),
                        feedVisit: UUID(), selectionEpoch: 0, workspaceVisit: UUID())
    }

    private func offer(_ text: String) -> RetryConfirmation {
        RetryConfirmation(messageID: "same-source-row", visit: makeVisit(owner: FeedOwner()),
                          prompt: text, files: [], images: [])
    }
}
