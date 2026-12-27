import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

@Suite("Ordinary inline navigation receipts")
struct OrdinaryInlineReadingTargetTests {
    @Test func existingTargetMustSurviveTheOrdinaryDisplayProjectionWithExactBytes() {
        let nfc = "\u{00e9}"
        let nfd = "e\u{0301}"
        #expect(nfc == nfd)
        let shown = [Message(id: nfd, role: .user, content: "saved question")]
        #expect(OrdinaryInlineReadingTarget.isRendered(nfd, prefixID: nfd, display: shown))
        #expect(!OrdinaryInlineReadingTarget.isRendered(nfc, prefixID: nfd, display: shown))
        #expect(!OrdinaryInlineReadingTarget.isRendered(nfd, prefixID: nfd, display: []))
        #expect(!OrdinaryInlineReadingTarget.isRendered(nfd, prefixID: nil, display: shown))
    }

    @Test func sameIDFailsAfterPageReplacementOrNativeDocumentRemount() {
        let scene = UUID(), mount = UUID(), lease = UUID(), epoch = UUID()
        let scroll = NSObject(), clip = NSObject(), document = NSObject(), window = NSObject()
        let newDocument = NSObject()
        let owner = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "chat", displayGeneration: UUID())
        let stamp = PassiveLazyPrependStamp(owner: owner, projectRoot: "/synthetic", hydrationVisitID: UUID(),
                                           sourceRevision: UUID(), revision: UUID())
        let page = UUID()
        func attached(to document: NSObject) -> PassiveChatScrollReceipt {
            .init(sceneID: scene, mountID: mount, lease: lease, scroll: ObjectIdentifier(scroll),
                  clip: ObjectIdentifier(clip), document: ObjectIdentifier(document),
                  window: ObjectIdentifier(window), bindingEpoch: epoch)
        }
        let receipt = OrdinaryInlineReadingTarget(messageID: Data("u2".utf8), pageID: page,
                                                  nativeStamp: stamp, attachment: attached(to: document))
        #expect(receipt.matches("u2", pageID: page, nativeStamp: stamp, attachment: attached(to: document)))
        #expect(!receipt.matches("u3", pageID: page, nativeStamp: stamp, attachment: attached(to: document)))
        #expect(!receipt.matches("u2", pageID: UUID(), nativeStamp: stamp, attachment: attached(to: document)))
        #expect(!receipt.matches("u2", pageID: page, nativeStamp: stamp, attachment: attached(to: newDocument)))
    }
}
