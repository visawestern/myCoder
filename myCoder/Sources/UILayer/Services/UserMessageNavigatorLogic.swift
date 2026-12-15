import SwiftUI

/// Ключи preference ленты чата (SwiftUI): кадры строк, вьюпорт и нижний сентинел.

package struct ChatRowFrameKey: PreferenceKey {
    package static var defaultValue: [String: CGRect] = [:]

    package static func reduce(value: inout [String: CGRect],
                       nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

package struct ChatViewportFrameKey: PreferenceKey {
    package static var defaultValue: CGRect = .zero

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

    package static func reduce(value: inout CGRect,
                       nextValue: () -> CGRect) {
        value = nextValue()
    }
}
