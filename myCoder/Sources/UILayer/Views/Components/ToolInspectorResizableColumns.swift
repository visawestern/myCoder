import SwiftUI

/// Persisted column width is needed only while a tool inspector is open.
/// Collapsed history/tool rows never instantiate an unrelated profile-backed
/// layout setting or subscribe to its changes.
@MainActor
struct ToolInspectorResizableColumns<Content: View>: View {
    @AppStorage("com.mycoder.toolInspector.sidebarWidth") private var width: Double = 120
    @ViewBuilder let content: (Binding<Double>) -> Content

    var body: some View {
        content($width)
    }
}
