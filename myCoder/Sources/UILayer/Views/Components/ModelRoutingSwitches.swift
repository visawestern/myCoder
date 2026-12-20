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
    /// Модель цепочки → поддерживает ли её транспорт ротацию.
    @State private var rotationSupported: [String: Bool] = [:]

    @State private var rowFrames: [Int: CGRect] = [:]
    @GestureState private var destination: Int?
    @Namespace private var listSpace

    private var rotation: [ModelAssignment] { appState.modelRoutingConfiguration.rotation }

    private var capturedPrimary: ModelAssignment? {
        let environment = appState.environment
        return environment.directRotationPresentation.primary(for: appState.selectedSession?.id,
                                                             phases: environment.turnPhases)
    }

    package var body: some View {
        let primary = capturedPrimary
        let lastAnswer = appState.environment.directRotationPresentation.lastCompletedAnswer(
            for: appState.selectedSession?.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(L.t("Model rotation"))
                    .interfaceFont(size: 10, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer()
                addMenu
            }
            Text(L.t("The model selected for the turn is tried first. Drag to change backup priority for the next request. Unavailable models are checked after 5 minutes, regardless of the provider’s reset time. Stop cancels the wait."))
                .interfaceFont(size: 9)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 6) {
                    if let fixedPrimary = ModelRoutingSwitchesLogic.standalonePrimary(primary, backups: rotation) {
                        primaryRow(fixedPrimary, now: context.date)
                    }
                    ForEach(Array(rotation.enumerated()), id: \.offset) { index, assignment in
                        row(index: index, assignment: assignment, primary: primary,
                            lastAnswer: lastAnswer, now: context.date)
                    }
                }
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: listSpace)
            // The list owns the gesture across countdown updates and row redraws.
            .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .local)
                .updating($destination) { value, state, _ in
                    guard ModelRoutingSwitchesLogic.dropIndex(
                        value.startLocation, frames: rowFrames, count: rotation.count) != nil else { return }
                    state = ModelRoutingSwitchesLogic.dropIndex(
                        value.location, frames: rowFrames, count: rotation.count)
                }
                .onEnded { value in
                    if let next = ModelRoutingSwitchesLogic.movingByDrag(
                        appState.modelRoutingConfiguration, from: value.startLocation,
                        to: value.location, frames: rowFrames) { apply(next) }
                })
        }
        .onAppear(perform: load)
    }

    /// - Input: причина временного исключения модели из цепочки.
    /// - Output: ключ строки с оставшимся временем.
    /// - What: отказ в доступе, отсутствие модели и квота требуют разных действий.
    /// - Dependencies: ModelCooldownReason.
    package static func countdownFormat(_ reason: ModelCooldownReason?) -> String {
        switch reason {
        case .credentialsRejected: return "Key rejected — checking in %@"
        case .notFound: return "Model not found — checking in %@"
        case .rateLimited: return "In limit — checking in %@"
        case .unavailable, nil: return "Unavailable — checking in %@"
        }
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

    /// - Input: captured primary and timeline time.
    /// - Output: a status row with no reorder or remove controls.
    /// - What: the model actually tried first may not be in the editable backup list.
    /// - Dependencies: ModelRoutingPanelLogic, status.
    private func primaryRow(_ assignment: ModelAssignment, now: Date) -> some View {
        let key = "\(assignment.providerID)::\(assignment.modelID)"
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "pin")
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(width: 16, height: 16)
                modelLabel(assignment)
                Text(L.t("Primary for this turn"))
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.success)
            }
            status(key: key, supported: true, now: now)
        }
    }

    /// - Input: позиция, модель, основной маршрут, последний ответ этого чата и время.
    /// - Output: строка очереди: номер, имя, статус и кнопки.
    /// - What: строку можно перетащить на другую позицию (порядок задаёт
    ///   пользователь), «выше» и «×» остаются для клавиатуры/точности; статус
    ///   живой: «основная для этого хода», «ответила последней», «в лимите — проверка через
    ///   m:ss», «пауза кончилась — проверит следующий запрос» (п. 1.8: срок
    ///   паузы ещё не подтверждение), «работает», а для транспорта без
    ///   ротации — честная пометка.
    /// - Dependencies: `ModelRoutingSwitchesLogic`, `ModelCooldownStore`,
    ///   `ModelRotationLogic`, `ModelRoutingPanelLogic.assignmentLabel`.
    private func row(index: Int, assignment: ModelAssignment, primary: ModelAssignment?,
                     lastAnswer: ModelAssignment?, now: Date) -> some View {
        let key = "\(assignment.providerID)::\(assignment.modelID)"
        let answeredLast = lastAnswer.map { ModelRoutingSwitchesLogic.sameModel($0, assignment) } ?? false
        let isPrimary = primary.map { ModelRoutingSwitchesLogic.sameModel($0, assignment) } ?? false
        let isSelected = assignment.providerID == appState.selectedProviderID
            && assignment.modelID == appState.selectedModel
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
                    .help(L.t("Drag to reorder"))
                Text("\(index + 1).")
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
                modelLabel(assignment)
                if isPrimary {
                    Text(L.t("Primary for this turn"))
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.success)
                } else if isSelected {
                    Text(L.t("Selected model"))
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                }
                if answeredLast && !isPrimary {
                    Text(L.t("answered last"))
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                }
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
            status(key: key, supported: rotationSupported[key] != false, now: now)
        }
        .contentShape(Rectangle())
        .background(destination == index ? Color.mimo.brand.opacity(0.18) : Color.clear)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(listSpace))
        } action: { frame in
            rowFrames[index] = frame
        }
    }

    /// - Input: provider/model display assignment.
    /// - Output: one shared label for primary and backup rows.
    /// - What: truncates only the name, leaving room for the status badges.
    /// - Dependencies: ModelRoutingPanelLogic.
    private func modelLabel(_ assignment: ModelAssignment) -> some View {
        Text(ModelRoutingPanelLogic.assignmentLabel(assignment, names: names))
            .interfaceFont(size: 10)
            .foregroundColor(Color.mimo.textPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    /// - Input: cooldown key, whether the route can rotate, timeline time.
    /// - Output: the live status and optional provider-reported reset.
    /// - What: renders the same countdown for the primary and backups.
    /// - Dependencies: ModelCooldownStore, ModelRotationLogic.
    private func status(key: String, supported: Bool, now: Date) -> some View {
        let cooldowns = appState.environment.modelCooldowns
        return HStack(spacing: 8) {
            if !supported {
                Text(L.t("Rotation does not work for this transport yet"))
                    .foregroundColor(Color.mimo.warning)
            } else {
                switch cooldowns.availability(for: key, now: now) {
                case .resting(let until, let claimed):
                    Text(L.t(Self.countdownFormat(cooldowns.cooldownReason(for: key)),
                             ModelRotationLogic.humanDuration(until.timeIntervalSince(now))))
                        .foregroundColor(Color.mimo.warning)
                    if let claimed, claimed > now {
                        Text(L.t("provider: reset in %@ (not used)",
                                  ModelRotationLogic.humanDuration(claimed.timeIntervalSince(now))))
                            .foregroundColor(Color.mimo.textMuted)
                    }
                case .checkDue:
                    Text(L.t("Ready to check on the next request"))
                        .foregroundColor(Color.mimo.warning)
                case .working:
                    Text(L.t("Working"))
                        .foregroundColor(Color.mimo.success)
                }
            }
        }
        .interfaceFont(size: 9)
        .padding(.leading, 18)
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
        refreshRotationSupport()
    }

    /// - Input: текущая конфигурация и контекст транспортов. - Output: нет.
    /// - What: заполняет карту «модель цепочки → транспорт умеет ротацию»,
    ///   чтобы строка честно помечала модели без ротации (п. 1.8).
    /// - Dependencies: `RoleTransportResolver`.
    private func refreshRotationSupport() {
        let context = appState.roleTransportContext()
        var support: [String: Bool] = [:]
        for assignment in appState.modelRoutingConfiguration.rotation {
            if case .openAICompatible = RoleTransportResolver.kind(for: assignment, context: context) {
                support["\(assignment.providerID)::\(assignment.modelID)"] = true
            } else {
                support["\(assignment.providerID)::\(assignment.modelID)"] = false
            }
        }
        rotationSupported = support
    }

    /// - Input: новая конфигурация. - Output: нет.
    /// - What: записывает и сохраняет. - Dependencies: `save`.
    private func apply(_ next: ModelRoutingConfiguration) {
        appState.modelRoutingConfiguration = next
        save()
        refreshRotationSupport()
    }
}
