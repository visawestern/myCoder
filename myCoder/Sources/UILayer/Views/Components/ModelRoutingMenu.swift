import SwiftUI

/// The model has its own chip in single mode. Keep the full assignment
/// available on hover and announce it to VoiceOver even in icon-only mode.
package struct ModelRoutingMenu: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.composerSelectorCompact) private var compact
    @State private var isOpen = false

    package var body: some View {
        let fullLabel = appState.modelRoutingShortLabel()
        let title = appState.modelRoutingConfiguration.mode == .single
            ? LocalizationRuntime.t("Single", language: appState.appLanguage) : fullLabel
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.modelRoutingConfiguration.mode == .perRole
                      ? "point.3.connected.trianglepath.dotted" : "arrow.triangle.swap")
                    .interfaceFont(size: 11)
                    .foregroundColor(appState.modelRoutingConfiguration.mode == .perRole
                                     ? Color.mimo.brand : Color.mimo.textMuted)
                if !compact {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            Text(title).interfaceFont(size: 11)
                            Image(systemName: "chevron.down")
                                .interfaceFont(size: 8, weight: .semibold)
                        }
                        .fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            }
            .foregroundColor(Color.mimo.textSecondary)
            .composerChip()
        }
        .buttonStyle(HandCursorButtonStyle())
        .accessibilityIdentifier("composerRoutingChip")
        .accessibilityLabel(fullLabel)
        .help(fullLabel)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            // S12: содержимое — отдельный вид со снимком данных в @State:
            // каталог, имена провайдеров и предупреждения считаются один раз
            // при открытии, а не на каждой перерисовке AppState.
            ModelRoutingPanel()
        }
    }

}

/// Снимок данных панели маршрутизации: всё дорогое (диск, БД ключей,
/// каталог метаданных) считается один раз при открытии или при смене
/// конфигурации, а не на каждой перерисовке (S12, owner 2026-12-12).
package struct ModelRoutingPanelSnapshot {
    package struct Row {
        package let role: ModelRole
        package let override: ModelAssignment?
        package let vision: Bool?
        package let tools: Bool?
        package let warning: String?

        package init(role: ModelRole, override: ModelAssignment? = nil, vision: Bool? = nil, tools: Bool? = nil, warning: String? = nil) {
            self.role = role
            self.override = override
            self.vision = vision
            self.tools = tools
            self.warning = warning
        }
    }
    package let primary: ModelAssignment
    package let available: [String: [String]]
    package let providerNames: [String: String]
    package let chain: [ModelRole]
    package let rows: [ModelRole: Row]

    package init(primary: ModelAssignment, available: [String: [String]], providerNames: [String: String], chain: [ModelRole], rows: [ModelRole: Row]) {
        self.primary = primary
        self.available = available
        self.providerNames = providerNames
        self.chain = chain
        self.rows = rows
    }
}

/// Ключ пересчёта снимка: меняется при правке маршрутов, смене основной
/// модели, режима агента или каталога провайдеров.
private struct ModelRoutingPanelKey: Equatable {
    package let configuration: ModelRoutingConfiguration
    package let primary: ModelAssignment
    package let agentMode: String
    package let catalog: Int
}

/// Компактная панель маршрутизации: только настройки, пояснения — в
/// карточках по значку «i» (S12, owner 2026-12-12).
package struct ModelRoutingPanel: View {
    @EnvironmentObject package var appState: AppState
    @State private var snapshot: ModelRoutingPanelSnapshot?
    @State private var showsJournal = false

    private var isPerRole: Bool { appState.modelRoutingConfiguration.mode == .perRole }

    private var key: ModelRoutingPanelKey {
        ModelRoutingPanelKey(
            configuration: appState.modelRoutingConfiguration,
            primary: appState.primaryModelAssignment(),
            agentMode: appState.agentMode.rawValue,
            catalog: appState.serverProviders.count &* 31 &+ appState.customProviders.count
                &+ appState.modelRoutingRevision
        )
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            modeSection
            scopeSection
            ModelRoutingSwitchesSection(save: save)
            if isPerRole {
                Divider()
                if let snapshot {
                    chainSection(snapshot)
                    rolesSection(snapshot)
                } else {
                    Text(L.t("Loading…"))
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.textMuted)
                }
            }
            Divider()
            ModelRotationSection(save: save)
            Divider()
            journalSection
            Divider()
            PassiveRecordedFileJournalView()
            Divider()
            PassiveStoredProjectMemoryView()
        }
        .padding(10)
        .frame(width: 380)
        .background(Color.mimo.background)
        .onAppear { refresh() }
        .onChange(of: key) { _, _ in refresh() }
    }

    // MARK: - Data

    /// - Input: текущее состояние AppState.
    /// - Output: нет (обновляет `snapshot`).
    /// - What: строит снимок только в режиме ролей; в единой модели он не нужен.
    /// - Dependencies: `makeSnapshot`.
    private func refresh() {
        snapshot = isPerRole ? makeSnapshot() : nil
    }

    /// - Input: AppState (каталоги, конфигурация, режим агента).
    /// - Output: снимок панели.
    /// - What: один раз читает локальных/веб-провайдеров и ключи, считает
    ///   бейджи из РЕАЛЬНОГО каталога (`ModelMetadataResolver.resolve`,
    ///   `catalogVisionSupport`) и предупреждения до отправки.
    /// - Dependencies: `RoleTransportResolver`, `ModelMetadataStore`, `TurnRouteGraph`.
    private func makeSnapshot() -> ModelRoutingPanelSnapshot {
        let context = appState.roleTransportContext()
        let available = RoleTransportResolver.availableModels(context: context)
        var names: [String: String] = [:]
        for local in context.localProviders {
            if let name = local.name, !name.isEmpty { names[local.id] = name }
        }
        for option in appState.providerOptions where !option.name.isEmpty {
            names[option.id] = option.name
        }
        for custom in appState.customProviders where !custom.name.isEmpty {
            names[custom.id] = custom.name
        }
        let primary = appState.primaryModelAssignment()
        var missingKey: [String: Bool] = [:]
        var rows: [ModelRole: ModelRoutingPanelSnapshot.Row] = [:]
        for role in ModelRole.allCases {
            let override = appState.modelRoutingConfiguration.assignments[role]
            let effective = override ?? primary
            let tools = ModelMetadataResolver.resolve(
                modelID: effective.modelID,
                providerID: effective.providerID,
                serverModel: ProviderSettingsLogic.model(
                    for: effective.modelID,
                    in: appState.serverProviders,
                    providerID: effective.providerID
                ),
                override: ModelMetadataStore.override(
                    providerID: effective.providerID,
                    modelID: effective.modelID
                )
            )?.capabilities?.toolcall
            rows[role] = ModelRoutingPanelSnapshot.Row(
                role: role,
                override: override,
                vision: appState.catalogVisionSupport(for: effective),
                tools: tools,
                warning: assignmentWarning(for: effective, context: context, available: available,
                                           names: names, missingKey: &missingKey)
            )
        }
        return ModelRoutingPanelSnapshot(
            primary: primary,
            available: available,
            providerNames: names,
            chain: TurnRouteGraph.build(agentMode: appState.agentMode, disabledRoles: appState.modelRoutingConfiguration.disabledRoles).initialRoles,
            rows: rows
        )
    }

    /// Pre-send warning for an assignment that cannot execute honestly:
    /// web/unresolved transport, a model missing from the real catalog, or a
    /// custom provider without an API key. Shown BEFORE the first send.
    ///
    /// - Input: назначение, общий контекст, каталог, имена провайдеров,
    ///   кэш «нет ключа» (ключ читается из БД один раз на провайдера).
    /// - Output: RU-текст или nil.
    /// - What: честное предупреждение до первой отправки.
    /// - Dependencies: `RoleTransportResolver`, `CustomProvider.getSecureAPIKey`.
    private func assignmentWarning(for assignment: ModelAssignment,
                                   context: RoleTransportContext,
                                   available: [String: [String]],
                                   names: [String: String],
                                   missingKey: inout [String: Bool]) -> String? {
        guard assignment.isComplete else {
            return L.t("No model selected — sending will end with an honest error.")
        }
        let provider = ModelRoutingPanelLogic.providerName(assignment.providerID, names: names)
        switch RoleTransportResolver.kind(for: assignment, context: context) {
        case .unresolved:
            return L.t("Provider “%@” is unavailable, disabled, or its model was removed.", provider)
        case .openAICompatible, .mimoServe, .acp:
            break
        }
        if !(available[assignment.providerID]?.contains(assignment.modelID) ?? false) {
            return L.t("Model %@ is not in the provider %@ catalog.", assignment.modelID, provider)
        }
        if let custom = appState.customProviders.first(where: { $0.id == assignment.providerID }) {
            let missing = missingKey[custom.id] ?? (custom.getSecureAPIKey() ?? "").isEmpty
            missingKey[custom.id] = missing
            if missing { return L.t("Provider %@ has no API key — sending will fail.", custom.name) }
        }
        return nil
    }

    // MARK: - Scope helpers

    /// - Input: нет. - Output: нормализованный путь проекта текущего чата.
    /// - What: ключ хранения маршрутов проекта. - Dependencies: `SessionProjectRootLogic`.
    private func projectRoot() -> String {
        SessionProjectRootLogic.resolve(
            sessionDirectory: appState.selectedSession?.directory,
            selectedWorkspacePath: appState.selectedWorkspace?.path
        )
    }

    private var sessionID: String? { appState.selectedSession?.id }

    /// - Input: текущая конфигурация. - Output: нет.
    /// - What: сохраняет маршруты в выбранную область. - Dependencies: `saveModelRouting`.
    private func save() {
        appState.saveModelRouting(projectRoot: projectRoot(), sessionID: sessionID)
    }

    /// - Input: true — область чата. - Output: нет.
    /// - What: переключает область и перечитывает СОХРАНЁННУЮ конфигурацию
    ///   (сначала чат, иначе проект). - Dependencies: `ModelRoutingStore`.
    private func switchScope(toChat: Bool) {
        appState.modelRoutingScopeIsChat = toChat
        let store = appState.modelRoutingStore
        if toChat {
            appState.modelRoutingConfiguration =
                store.chatConfiguration(sessionID: sessionID ?? "")
                ?? store.projectConfiguration(projectRoot: projectRoot())
                ?? ModelRoutingConfiguration()
        } else {
            appState.modelRoutingConfiguration =
                store.projectConfiguration(projectRoot: projectRoot())
                ?? ModelRoutingConfiguration()
        }
    }

    // MARK: - Sections

    /// - Input: заголовок и тема. - Output: строка заголовка секции с «i».
    /// - What: единый вид заголовков. - Dependencies: `RoutingInfoButton`.
    private func sectionHeader(_ title: String, topic: ModelRoutingInfoTopic,
                               chain: [ModelRole] = []) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .interfaceFont(size: 10, weight: .semibold)
                .foregroundColor(Color.mimo.textMuted)
            RoutingInfoButton(topic: topic, chainRoles: chain)
            Spacer(minLength: 0)
        }
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionHeader(L.t("Routing mode"), topic: .mode)
            HStack(spacing: 6) {
                modePill(.single, title: L.t("Single model"), symbol: "cpu")
                modePill(.perRole, title: L.t("Per-role routes"), symbol: "point.3.connected.trianglepath.dotted")
            }
        }
    }

    /// - Input: режим, подпись, иконка. - Output: кнопка-пилюля режима.
    /// - What: смена режима не стирает назначения ролей.
    /// - Dependencies: `ModelRoutingConfiguration.changingMode`.
    private func modePill(_ mode: ModelRoutingMode, title: String, symbol: String) -> some View {
        let selected = appState.modelRoutingConfiguration.mode == mode
        return Button {
            appState.modelRoutingConfiguration = appState.modelRoutingConfiguration.changingMode(to: mode)
            save()
        } label: {
            Label(title, systemImage: symbol)
                .interfaceFont(size: 11, weight: selected ? .semibold : .regular)
                .foregroundColor(selected ? Color.mimo.brand : Color.mimo.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? Color.mimo.brand.opacity(0.14) : Color.mimo.surface))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .stroke(selected ? Color.mimo.brand.opacity(0.5) : Color.clear, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }

    private var scopeSection: some View {
        HStack(spacing: 6) {
            Text(L.t("Scope:"))
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
            scopeButton(L.t(AppLocalizationKey.locGoal), isChat: false)
            scopeButton(L.t("Chat"), isChat: true)
            RoutingInfoButton(topic: .scope)
            Spacer()
        }
    }

    /// - Input: подпись, true — чат. - Output: кнопка области.
    /// - What: чат недоступен без выбранного чата. - Dependencies: `switchScope`.
    private func scopeButton(_ title: String, isChat: Bool) -> some View {
        let isSelected = appState.modelRoutingScopeIsChat == isChat
        return Button {
            switchScope(toChat: isChat)
        } label: {
            Text(title)
                .interfaceFont(size: 10, weight: isSelected ? .semibold : .regular)
                .foregroundColor(isSelected ? Color.mimo.brand : Color.mimo.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(isSelected ? Color.mimo.brand.opacity(0.12) : Color.clear))
        }
        .buttonStyle(HandCursorButtonStyle())
        .disabled(isChat && sessionID == nil)
        .help(isChat && sessionID == nil ? L.t("Select a chat first") : "")
    }

    /// - Input: снимок. - Output: строка цепочки иконками + предупреждение.
    /// - What: `chainPreview` уходит в подсказку, схема — в карточку «i».
    /// - Dependencies: `RoutingChainStrip`, `modelRoutingUsesMultipleProviders`.
    private func chainSection(_ snapshot: ModelRoutingPanelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(L.t("Turn chain"), topic: .chain, chain: snapshot.chain)
            RoutingChainStrip(roles: snapshot.chain)
                .help(TurnRouteGraph.build(agentMode: appState.agentMode, disabledRoles: appState.modelRoutingConfiguration.disabledRoles).chainPreview)
            if appState.modelRoutingUsesMultipleProviders() {
                Label(L.t("The chain sends data to several providers. Check that this is allowed for your code and data."),
                      systemImage: "exclamationmark.triangle.fill")
                    .interfaceFont(size: 9)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// - Input: снимок. - Output: роли цепочки, затем остальные; массовые действия.
    /// - What: строки ролей без описаний. - Dependencies: `roleRow`.
    private func rolesSection(_ snapshot: ModelRoutingPanelSnapshot) -> some View {
        let others = ModelRole.allCases.filter { !snapshot.chain.contains($0) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(L.t("Roles"))
                    .interfaceFont(size: 10, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer()
                // «Применить ко всем»: текущая основная модель на каждую роль.
                Button(L.t("Apply to all")) {
                    for role in ModelRole.allCases {
                        appState.modelRoutingConfiguration.assignments[role] = snapshot.primary
                    }
                    save()
                }
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.brand)
                .buttonStyle(HandCursorButtonStyle())
                // «Сбросить к единой»: режим single, назначения ролей сохраняются.
                Button(L.t("Reset to single")) {
                    appState.modelRoutingConfiguration = appState.modelRoutingConfiguration.changingMode(to: .single)
                    save()
                }
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textSecondary)
                .buttonStyle(HandCursorButtonStyle())
            }
            ForEach(snapshot.chain, id: \.self) { role in roleRow(role, snapshot) }
            if !others.isEmpty {
                Text(L.t("Other roles"))
                    .interfaceFont(size: 9, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(.top, 4)
                ForEach(others, id: \.self) { role in roleRow(role, snapshot) }
            }
        }
    }

    /// - Input: роль и снимок. - Output: строка роли: иконка, имя, «i»,
    ///   бейджи каталога, выбор модели, сброс; предупреждение одной строкой.
    /// - What: настройка роли без простыни текста.
    /// - Dependencies: `ModelRoutingRolePicker`, `RoutingInfoButton`.
    private func roleRow(_ role: ModelRole, _ snapshot: ModelRoutingPanelSnapshot) -> some View {
        let row = snapshot.rows[role]
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                RoutingRoleIcon(role: role)
                Text(L.t(role.displayName))
                    .interfaceFont(size: 11, weight: .medium)
                    .foregroundColor(Color.mimo.textPrimary)
                    .lineLimit(1)
                RoutingInfoButton(topic: .role(role))
                Spacer(minLength: 4)
                // Бейджи — только из РЕАЛЬНОГО каталога; nil = «не сообщается».
                if row?.vision == true { badge(system: "eye.fill", help: "vision") }
                if row?.tools == true { badge(system: "wrench.fill", help: "tools") }
                ModelRoutingRolePicker(
                    role: role,
                    override: row?.override,
                    primary: snapshot.primary,
                    available: snapshot.available,
                    providerNames: snapshot.providerNames
                ) { assignment in
                    appState.modelRoutingConfiguration.assignments[role] = assignment
                    save()
                }
            }
            if let warning = row?.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .interfaceFont(size: 9)
                    .foregroundColor(.orange)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(warning)
                    .padding(.leading, 24)
            }
        }
    }

    /// - Input: SF Symbol и подсказка. - Output: маленький бейдж возможности.
    /// - What: иконка вместо текста, имя — в подсказке. - Dependencies: `Color.mimo`.
    private func badge(system: String, help: String) -> some View {
        Image(systemName: system)
            .interfaceFont(size: 8)
            .foregroundColor(Color.mimo.brand)
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.mimo.brand.opacity(0.12)))
            .help(help)
    }

    // MARK: - Journal

    private var journalSection: some View {
        let selectedChat = sessionID
        let count = RoutingJournalTimelinePresentation.count(sessionID: selectedChat, entries: appState.modelRouteJournal)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    showsJournal.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showsJournal ? "chevron.down" : "chevron.right")
                            .interfaceFont(size: 8, weight: .semibold)
                        Text(L.t("Routing journal (%d)", count))
                            .interfaceFont(size: 10, weight: .semibold)
                    }
                    .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                RoutingInfoButton(topic: .journal)
                Spacer()
                if showsJournal && count > 0 {
                    Button(L.t("Clear")) {
                        if let sessionID { appState.modelRouteJournalStore.clear(sessionID: sessionID) }
                        appState.modelRouteJournal = []
                    }
                    .interfaceFont(size: 10)
                    .buttonStyle(HandCursorButtonStyle())
                }
            }
            if showsJournal {
                journalList(sessionID: selectedChat, count: count)
            }
        }
    }

    /// - Input: actual selected chat and exact count from the existing snapshot.
    /// - Output: bounded read-only timeline in recorded order.
    /// - What: no new storage read, result-body projection or routing action.
    /// - Dependencies: RoutingJournalTimelinePresentation.
    private func journalList(sessionID: String?, count: Int) -> some View {
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: sessionID, entries: appState.modelRouteJournal)
        return VStack(alignment: .leading, spacing: 4) {
            Text(L.t("Recorded route roles and assignments are not independent proof of work or review."))
                .interfaceFont(size: 9)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                Text(L.t("No route records for this chat"))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
            } else {
                if count > rows.count {
                    Text(L.t("Showing latest %d records", rows.count))
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(rows) { entry in RoutingJournalTimelineRow(entry: entry) }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
    }
}
