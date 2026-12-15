import SwiftUI

/// Тонкая полоса вкладок проектов над чатом (аналог вкладок браузера).
/// Каждая вкладка — недавний проект; её можно закрыть, выбрать или открыть новую.
package struct ProjectTabStripView: View {
    @EnvironmentObject package var appState: AppState

    private var tabs: [ProjectTab] {
        ProjectTabStripLogic.makeTabs(
            projects: appState.workspaces,
            recentIDs: appState.recentProjectTabIDs,
            openIDs: appState.openProjectTabIDs)
    }

    package var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(tabs) { tab in
                    HStack(spacing: 5) {
                        Image(systemName: tab.id == ChatSession.standaloneProjectKey
                              ? "bubble.left" : "folder")
                            .interfaceFont(size: 10)
                        Text(tab.name)
                            .interfaceFont(size: 11)
                            .lineLimit(1)
                            .frame(maxWidth: 140)
                        Button {
                            appState.closeProjectTab(id: tab.id)
                        } label: {
                            Image(systemName: "xmark").interfaceFont(size: 9)
                        }
                        .buttonStyle(HandCursorButtonStyle())
                        .help(L.t("Close project tab"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(appState.selectedWorkspace?.id == tab.id
                                ? Color.mimo.border.opacity(0.7)
                                : Color.mimo.surface.opacity(0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture { appState.selectProjectTab(id: tab.id) }
                }
                Button {
                    appState.openProjectTab(id: appState.selectedWorkspace?.id
                                            ?? ChatSession.standaloneProjectKey)
                } label: {
                    Image(systemName: "plus").interfaceFont(size: 11)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t("Open a project tab"))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 28)
        .background(Color.mimo.background)
        .overlay(Rectangle().fill(Color.mimo.border).frame(height: 0.5), alignment: .bottom)
    }
}
