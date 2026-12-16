import SwiftUI

/// Router switches (owner 2026-12-13): router on/off, role tools on/off,
/// which roles of the chain run, the "planner + executor" preset.
/// All edits are pure (`ModelRoutingSwitchesLogic`) and saved at once.
package struct ModelRoutingSwitchesSection: View {
    @EnvironmentObject package var appState: AppState
    package let save: () -> Void

    private var configuration: ModelRoutingConfiguration { appState.modelRoutingConfiguration }
    private var isPerRole: Bool { configuration.mode == .perRole }

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { isPerRole },
                set: { apply(ModelRoutingSwitchesLogic.settingRouter(configuration, on: $0)) }
            )) {
                caption(L.t("Router: split the turn between role models"))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            if isPerRole {
                Toggle(isOn: Binding(
                    get: { configuration.rolesUseTools },
                    set: { value in
                        var copy = configuration
                        copy.rolesUseTools = value
                        apply(copy)
                    }
                )) {
                    caption(L.t("Planner and reviewer read the project, executor gets files and commands"))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                roleSwitches
            }
        }
    }

    private var roleSwitches: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(L.t("Roles in the chain"))
                    .interfaceFont(size: 10, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer()
                presetButton(L.t("Planner + executor")) {
                    ModelRoutingSwitchesLogic.applyingPlannerAndExecutor(configuration)
                }
                presetButton(L.t("All roles")) {
                    ModelRoutingSwitchesLogic.enablingAllRoles(configuration)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 2) {
                ForEach(ModelRoutingSwitchesLogic.switchableRoles, id: \.self) { role in
                    roleToggle(role)
                }
            }
        }
    }

    /// - Input: роль. - Output: флажок роли; обязательная роль закреплена.
    /// - What: выключенная роль пропускается в цепочке хода.
    /// - Dependencies: `ModelRoutingSwitchesLogic.settingRole/isLocked`.
    private func roleToggle(_ role: ModelRole) -> some View {
        let locked = ModelRoutingSwitchesLogic.isLocked(role, agentMode: appState.agentMode)
        return Toggle(isOn: Binding(
            get: { locked || configuration.isRoleEnabled(role) },
            set: { apply(ModelRoutingSwitchesLogic.settingRole(configuration, role, enabled: $0)) }
        )) {
            caption(L.t(role.displayName))
        }
        .toggleStyle(.checkbox)
        .disabled(locked)
        .help(locked ? L.t("This mode cannot run without this role") : "")
    }

    /// - Input: подпись и правка. - Output: кнопка набора ролей.
    /// - What: применяет готовый набор и сохраняет. - Dependencies: `apply`.
    private func presetButton(_ title: String,
                              _ edit: @escaping () -> ModelRoutingConfiguration) -> some View {
        Button(title) { apply(edit()) }
            .interfaceFont(size: 10)
            .foregroundColor(Color.mimo.brand)
            .buttonStyle(HandCursorButtonStyle())
    }

    /// - Input: текст. - Output: подпись переключателя.
    /// - What: единый мелкий шрифт панели. - Dependencies: `Color.mimo`.
    private func caption(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: 10)
            .foregroundColor(Color.mimo.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// - Input: новая конфигурация. - Output: нет.
    /// - What: записывает в AppState и сохраняет в выбранную область.
    /// - Dependencies: `save`.
    private func apply(_ next: ModelRoutingConfiguration) {
        appState.modelRoutingConfiguration = next
        save()
    }
}

/// Model rotation list (owner 2026-12-13, item 5): when the current model hits
/// a limit or keeps failing, the turn continues on the next one in this order.
package struct ModelRotationSection: View {
    @EnvironmentObject package var appState: AppState
    package let save: () -> Void

    @State private var available: [String: [String]] = [:]
    @State private var names: [String: String] = [:]

    private var rotation: [ModelAssignment] { appState.modelRoutingConfiguration.rotation }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(L.t("Model rotation"))
                    .interfaceFont(size: 10, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer()
                addMenu
            }
            Text(L.t("On a limit or repeated errors the turn continues on the next model. An unavailable model is checked every 5 minutes, whatever reset time the provider claims, and the first one comes back as soon as it works. The turn never gives up by itself: only Stop ends it."))
                .interfaceFont(size: 9)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(rotation.enumerated()), id: \.offset) { index, assignment in
                row(index: index, assignment: assignment)
            }
        }
        .onAppear(perform: load)
    }

    private var addMenu: some View {
        Menu {
            ForEach(available.keys.sorted(), id: \.self) { provider in
                Menu(names[provider] ?? provider) {
                    ForEach(available[provider] ?? [], id: \.self) { model in
                        Button(model) {
                            apply(ModelRoutingSwitchesLogic.addingToRotation(
                                appState.modelRoutingConfiguration,
                                ModelAssignment(providerID: provider, modelID: model)
                            ))
                        }
                    }
                }
            }
        } label: {
            Label(L.t("Add model"), systemImage: "plus")
                .interfaceFont(size: 10)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// - Input: позиция и модель. - Output: строка очереди с кнопками.
    /// - What: «выше» меняет порядок, «×» убирает модель.
    /// - Dependencies: `ModelRoutingSwitchesLogic`, `ModelRoutingPanelLogic.assignmentLabel`.
    private func row(index: Int, assignment: ModelAssignment) -> some View {
        HStack(spacing: 6) {
            Text("\(index + 1).")
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
            Text(ModelRoutingPanelLogic.assignmentLabel(assignment, names: names))
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                apply(ModelRoutingSwitchesLogic.movingUpInRotation(appState.modelRoutingConfiguration, at: index))
            } label: { Image(systemName: "arrow.up") }
                .buttonStyle(HandCursorButtonStyle())
                .disabled(index == 0)
                .help(L.t("Move up"))
            Button {
                apply(ModelRoutingSwitchesLogic.removingFromRotation(appState.modelRoutingConfiguration, at: index))
            } label: { Image(systemName: "xmark") }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t("Remove"))
        }
    }

    /// - Input: AppState. - Output: нет (каталог моделей и имена провайдеров).
    /// - What: читает каталог один раз при открытии панели.
    /// - Dependencies: `RoleTransportResolver.availableModels`.
    private func load() {
        let context = appState.roleTransportContext()
        available = RoleTransportResolver.availableModels(context: context)
        var collected: [String: String] = [:]
        for local in context.localProviders {
            if let name = local.name, !name.isEmpty { collected[local.id] = name }
        }
        for option in appState.providerOptions where !option.name.isEmpty { collected[option.id] = option.name }
        for custom in appState.customProviders where !custom.name.isEmpty { collected[custom.id] = custom.name }
        names = collected
    }

    /// - Input: новая конфигурация. - Output: нет.
    /// - What: записывает и сохраняет. - Dependencies: `save`.
    private func apply(_ next: ModelRoutingConfiguration) {
        appState.modelRoutingConfiguration = next
        save()
    }
}
