import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Пилот: проверяем, что рендер реальных вью через NSHostingView работает в
/// тестовом процессе и исполняет body-цепочки (покрытие Views).
@MainActor
@Suite("View render pilot")
struct ViewRenderPilotTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("view-pilot"))
    }

    private func render<V: View>(_ view: V, state: AppState, size: CGSize = CGSize(width: 600, height: 400)) {
        let host = NSHostingView(rootView: view.environmentObject(state).defaultAppStorage(state.defaults))
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
        _ = host.intrinsicContentSize
    }

    @Test("AccessLevelMenu рендерится")
    func renderAccessLevelMenu() {
        render(AccessLevelMenu(), state: makeState())
    }

    @Test("ContentView рендерится")
    func renderContentView() {
        render(ContentView(), state: makeState(), size: CGSize(width: 1200, height: 800))
    }

    @Test("SidebarView рендерится")
    func renderSidebar() {
        render(SidebarView(), state: makeState())
    }
}
