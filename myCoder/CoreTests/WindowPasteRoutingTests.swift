import Testing
import MyCoderCore

@MainActor
@Suite("A menu paste cannot move to another window")
struct WindowPasteRoutingTests {
    private final class Window {}

    @Test func exactOwnerThenCapturedNativeResponder() {
        let a = Window()
        let b = Window()
        let sheet = Window()
        var key = b
        var chatRoutes: [String] = []
        var nativeRoutes: [ObjectIdentifier] = []

        func paste(in window: Window?) -> Bool {
            WindowPasteRouting.perform(
                forKeyWindow: window, isStillKey: { $0 === key },
                owner: { $0 === a ? "a" : $0 === b ? "b" : nil },
                pasteInOwnedChat: { owner, _ in
                    chatRoutes.append(owner)
                    return true
                },
                pasteToFirstResponder: { destination in
                    nativeRoutes.append(ObjectIdentifier(destination))
                    return true
                })
        }

        #expect(paste(in: b))
        #expect(chatRoutes == ["b"])
        #expect(nativeRoutes.isEmpty)
        #expect(!paste(in: a))
        #expect(!paste(in: nil))
        key = sheet
        #expect(paste(in: sheet))
        #expect(chatRoutes == ["b"])
        #expect(nativeRoutes == [ObjectIdentifier(sheet)])
    }

    @Test func cannotFallBackWhenTheOwnerChangesFocus() {
        let a = Window()
        let b = Window()
        var key = a
        var nativeCalled = false
        let didPaste = WindowPasteRouting.perform(
            forKeyWindow: a, isStillKey: { $0 === key }, owner: { _ in "a" },
            pasteInOwnedChat: { _, _ in
                key = b
                return false
            },
            pasteToFirstResponder: { _ in
                nativeCalled = true
                return true
            })
        #expect(!didPaste)
        #expect(!nativeCalled)
    }
}
