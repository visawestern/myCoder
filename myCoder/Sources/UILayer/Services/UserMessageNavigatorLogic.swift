import SwiftUI

/// Ключи preference ленты чата (SwiftUI): кадры строк, вьюпорт и нижний сентинел.

package struct ChatRowFrameKey: PreferenceKey {
    package static var defaultValue: [String: CGRect] = [:]

    /// - Input: `value`; `nextValue` — следующая порция якорей.
    /// - Output: нет (мержит в value).
    /// - What: объединяет словари, новые значения побеждают.
    /// - Dependencies: нет.
    package static func reduce(value: inout [String: CGRect],
                       nextValue: () -> [String: CGRect]) {
        let incoming = nextValue()
        guard !incoming.isEmpty else { return }
        if value.isEmpty {
            value = incoming
        } else {
            value.merge(incoming, uniquingKeysWith: { $1 })
        }
    }
}

package struct ChatViewportFrameKey: PreferenceKey {
    package static var defaultValue: CGRect = .zero

    /// - Input: `value`; `nextValue`.
    /// - Output: нет.
    /// - What: заменяет прямоугольник новым значением.
    /// - Dependencies: нет.
    package static func reduce(value: inout CGRect,
                       nextValue: () -> CGRect) {
        value = nextValue()
    }
}

/// Frame of the bottom sentinel in the chat scroll space. The old
/// `onAppear`/`onDisappear` pair was useless inside a `LazyVStack`: the sentinel
/// stays instantiated after the first layout, so "visible" never became false
/// and every streamed token yanked the reader to the bottom.
package struct ChatBottomFrameKey: PreferenceKey {
    package static var defaultValue: CGRect = .zero

    /// - Input: `value`; `nextValue`.
    /// - Output: нет.
    /// - What: заменяет прямоугольник новым значением.
    /// - Dependencies: нет.
    package static func reduce(value: inout CGRect,
                       nextValue: () -> CGRect) {
        value = nextValue()
    }
}
