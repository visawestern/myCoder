import Foundation

import MyCoderCore

/// Поля раскладки окна принадлежат `LayoutState`, связь с провайдерами —
/// `ProviderStatusState` (книга, п. 3.2). Здесь —
/// прежние имена для кода и привязок `$appState.showGoal`: чтение идёт в
/// `@Observable`-хранилище, поэтому представление следит только за своим
/// полем, а изменение раскладки не будит подписчиков `AppState`.
extension AppState {
    package var showTerminal: Bool {
        get { layout.showTerminal }
        set { layout.showTerminal = newValue }
    }
    package var showGoal: Bool {
        get { layout.showGoal }
        set { layout.showGoal = newValue }
    }
    package var consoleVisible: Bool {
        get { layout.consoleVisible }
        set { layout.consoleVisible = newValue }
    }
    package var consolePlacement: ConsolePlacement {
        get { layout.consolePlacement }
        set { layout.consolePlacement = newValue }
    }
    package var sidebarVisible: Bool {
        get { layout.sidebarVisible }
        set { layout.sidebarVisible = newValue }
    }

    /// Связь с провайдерами; кэш статуса выбранного провайдера живёт своим
    /// сроком (`providerConnectedCacheTTL`), как и раньше.
    package var providerConnectivity: [String: Bool] {
        get { providerStatus.connectivity }
        set { providerStatus.connectivity = newValue }
    }
    package var providerModelLoadMessages: [String: String] {
        get { providerStatus.modelLoadMessages }
        set { providerStatus.modelLoadMessages = newValue }
    }
}
