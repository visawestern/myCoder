import SwiftUI

/// One visible header anchor after ViewThatFits chooses either toolbar.
@MainActor
package struct WorkspaceArchivePopoverPresenter<Full: View, Compact: View, Popup: View>: View {
    @Binding private var isPresented: Bool
    private let full: Full
    private let compact: Compact
    private let popup: Popup

    /// - Input: a window-owned presentation binding and the existing view builders.
    /// - Output: one native popover attachment over the currently fitted header.
    /// - What: builds harmless view values; popup lifecycle remains SwiftUI-owned.
    /// - Dependencies: Binding, ViewThatFits and SwiftUI popover.
    package init(isPresented: Binding<Bool>, @ViewBuilder full: () -> Full,
                 @ViewBuilder compact: () -> Compact, @ViewBuilder popup: () -> Popup) {
        _isPresented = isPresented
        self.full = full()
        self.compact = compact()
        self.popup = popup()
    }

    package var body: some View {
        ViewThatFits(in: .horizontal) {
            full
            compact
        }
        .padding(.bottom, 6)
        .popover(isPresented: $isPresented) { popup }
    }
}

/// Return the actual Button, not a wrapper, preserving caller styles and menus.
@MainActor
package enum WorkspaceArchivePopoverControls {
    /// - Input: this header's binding and its existing label builder.
    /// - Output: a Button toggling only the supplied binding.
    /// - What: the full and overflow triggers share the same presentation action.
    /// - Dependencies: SwiftUI Binding and Button.
    package static func trigger<Label: View>(isPresented: Binding<Bool>,
                                             @ViewBuilder label: () -> Label) -> Button<Label> {
        let content = label()
        return Button(action: { isPresented.wrappedValue.toggle() }) { content }
    }
}
