import SwiftUI

/// Кнопка композера «все инструменты на этот ход» (книга, п. 2.3): снимает
/// сужение контракта классификатором и профилем, оставляя только политику
/// режима агента. Включённое состояние видно по залитой иконке.
package struct ForceAllToolsButton: View {
    @EnvironmentObject package var appState: AppState

    package init() {}

    package var body: some View {
        Button {
            appState.forceAllToolsForTurn.toggle()
        } label: {
            Image(systemName: appState.forceAllToolsForTurn
                ? "wrench.and.screwdriver.fill" : "wrench.and.screwdriver")
                .foregroundColor(appState.forceAllToolsForTurn
                    ? Color.mimo.brand : Color.mimo.textSecondary)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t("Give this turn every tool the mode allows"))
        .accessibilityIdentifier("forceAllToolsButton")
    }
}
