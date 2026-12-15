import Foundation
import AppKit
import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Zero-size probe placed inside the chat `ScrollView` content. On insertion
/// it climbs to the enclosing NSScrollView and hands it to the bridge.
package struct ChatScrollProbe: NSViewRepresentable {

    package init() {}

    /// - Input: SwiftUI-контекст representable.
    /// - Output: новая `ChatScrollProbeView` (нулевой размер).
    /// - What: создаёт пробу, которая при вставке в иерархию найдёт NSScrollView.
    /// - Dependencies: `ChatScrollProbeView`.
    package func makeNSView(context: Context) -> NSView {
        ChatScrollProbeView()
    }

    /// - Input: существующая проба и контекст.
    /// - Output: нет.
    /// - What: передаёт enclosing scroll view в мост `ChatScrollBridge`.
    /// - Dependencies: `ChatScrollBridge.shared.attach`.
    package func updateNSView(_ nsView: NSView, context: Context) {
        ChatScrollBridge.shared.attach(from: nsView)
    }
}

package final class ChatScrollProbeView: NSView {
    package override var isFlipped: Bool { true }
    package override var intrinsicContentSize: NSSize { .zero }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: если scroll view ещё не найден, повторяет attach после паузы 200 мс (SwifUI могла ещё не выстроить иерархию).
    /// - Dependencies: `ChatScrollBridge.shared`.
    private func retryAttach() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            let attached = ChatScrollBridge.shared.scrollView != nil
            guard !attached else { return }
            ChatScrollBridge.shared.attach(from: self)
        }
    }

    /// - Input: нет (вызов AppKit при смене superview).
    /// - Output: нет.
    /// - What: при появлении в иерархии ставит мост на enclosing NSScrollView и запускает retry.
    /// - Dependencies: `ChatScrollBridge.shared.attach`, `retryAttach()`.
    package override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard superview != nil else { return }
        Task { @MainActor in
            ChatScrollBridge.shared.attach(from: self)
        }
        retryAttach()
    }

    /// - Input: нет (вызов AppKit при смене window).
    /// - Output: нет.
    /// - What: при появлении в окне ставит мост на enclosing NSScrollView и запускает retry.
    /// - Dependencies: `ChatScrollBridge.shared.attach`, `retryAttach()`.
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        Task { @MainActor in
            ChatScrollBridge.shared.attach(from: self)
        }
        retryAttach()
    }
}
