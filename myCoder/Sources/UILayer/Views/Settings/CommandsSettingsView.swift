import SwiftUI

extension ComposerCommandRequest {
    /// - Input: the originally displayed row, fresh row state and live file/enabled check.
    /// - Output: the existing insertion-only action, or nil for a retired row.
    /// - What: stale Settings buttons cannot insert disabled, deleted or substituted commands.
    /// - Dependencies: exact registry identity and the existing draft-only routing.
    static func refreshedCustomSettingsAction(offered: CommandEntry, current: [CommandEntry],
                                              isAvailable: (CommandEntry) -> Bool) -> Self? {
        guard offered.isEnabled, let live = current.first(where: {
            $0.id.utf8.elementsEqual(offered.id.utf8) && $0.name.utf8.elementsEqual(offered.name.utf8)
                && $0.path.utf8.elementsEqual(offered.path.utf8)
        }), let insertion = settingsAction(forCustom: live), isAvailable(live) else { return nil }
        return insertion
    }
}

private struct OwnedCommandDeletion: Identifiable {
    let entry: CommandEntry
    let state: OwnedCommandDisabledStateStore
    let home: URL
    var id: String { entry.id }
}

package struct CommandsSettingsView: View {
    @EnvironmentObject package var appState: AppState
    @State private var searchQuery = ""
    @State private var commands: [CommandEntry] = []
    @State private var editor: CommandEditorModel?
    @State private var commandToDelete: OwnedCommandDeletion?
    @State private var commandStateUnavailable = false
    @State private var loadedCommandState: OwnedCommandDisabledStateStore?
    @State private var loadedCommandHome: URL?

    private var filtered: [CommandEntry] {
        AgentResourcesLoader.filterEntries(commands, query: searchQuery) { $0.name }
    }

    private var builtIns: [SlashCommand] {
        SlashCommandRegistry.builtInCommands.filter { cmd in
            let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            return cmd.name.localizedCaseInsensitiveContains(query)
                || cmd.description.localizedCaseInsensitiveContains(query)
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L.t(AppLocalizationKey.locCommands))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)

            Text(L.t(AppLocalizationKey.locCommandsSubtitle))
                .interfaceFont(size: 14)
                .foregroundColor(Color.mimo.textSecondary)

            if !appState.supportsToolcallForSelection {
                Text(L.t(AppLocalizationKey.locToolsUnavailableForTheCurrentModelProvider))
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.warning)
            }

            TextField(L.t(AppLocalizationKey.locSearchCommands), text: $searchQuery)
                .zcodeTextFieldStyle()

            // Built-in section (read-only; always available).
            Text(L.t(AppLocalizationKey.locBuiltInCommands))
                .interfaceFont(size: 12, weight: .semibold)
                .foregroundColor(Color.mimo.textMuted)
            ForEach(builtIns, id: \.id) { cmd in
                builtInRow(cmd)
            }

            // Custom commands section (full CRUD).
            HStack {
                Text(L.t(AppLocalizationKey.locCustomCommands))
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer()
                Button(action: {
                    guard let state = loadedCommandState, let home = loadedCommandHome else { return }
                    editor = CommandEditorModel(homeDirectory: home, commandState: state)
                }) {
                    Label(L.t(AppLocalizationKey.locNewCommand), systemImage: "plus")
                        .interfaceFont(size: 12, weight: .medium)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(L.t(AppLocalizationKey.locNewCommand))
                .disabled(commandStateUnavailable)
            }

            if commandStateUnavailable {
                Text(L.t(AppLocalizationKey.locCommandSettingsUnavailable))
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.error)
            } else if filtered.isEmpty {
                settingsEmptyState(L.t(AppLocalizationKey.locNoUserCommands), subtitle: L.t(AppLocalizationKey.locAddCommand))
            } else {
                ForEach(filtered) { command in
                    commandRow(command)
                }
            }
        }
        .onAppear(perform: reload)
        .sheet(item: $editor) { model in
            CommandEditorSheet(model: model, onSaved: { reload() }, homeDirectory: model.homeDirectory,
                commandState: model.commandState)
        }
        .alert(item: $commandToDelete) { pending in
            Alert(
                title: Text(L.t(AppLocalizationKey.locDeleteCommandConfirmation).replacingOccurrences(of: "{0}", with: pending.entry.name)),
                primaryButton: .destructive(Text(L.t(AppLocalizationKey.locDelete))) {
                    mutateCommandState {
                        guard try CommandFileManager.delete(named: pending.entry.name,
                            homeDirectory: pending.home, state: pending.state) else {
                            throw CommandFileError.notFound(pending.entry.name)
                        }
                    }
                },
                secondaryButton: .cancel(Text(L.t(AppLocalizationKey.locCancel)))
            )
        }
    }

    /// - Input: встроенная команда.
    /// - Output: строка списка встроенных команд.
    /// - What: показывает иконку/имя/описание команды.
    /// - Dependencies: `SlashCommand`, `Color.mimo`.
    private func builtInRow(_ cmd: SlashCommand) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: cmd.icon)
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textMuted)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(cmd.displayName)
                    .interfaceFont(size: 13, weight: .medium)
                    .foregroundColor(Color.mimo.textPrimary)
                Text(cmd.description)
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if case .builtIn(let action) = cmd.kind, let request = ComposerCommandRequest.settingsAction(for: action) {
                let title = request.insertsDraft ? L.t(AppLocalizationKey.locInsertCommand)
                    : CommandActionCopy.run.text(appState.appLanguage == .russian)
                Button(title) { appState.requestComposerCommand(request) }
            } else {
                Text(L.t(AppLocalizationKey.locBuiltInCommands))
                    .interfaceFont(size: 10, weight: .medium)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.mimo.subtleFill)
                    .clipShape(Capsule())
            }
        }
        .padding(12)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// - Input: пользовательская команда.
    /// - Output: строка команды с действиями.
    /// - What: рисует статус, имя и кнопки правки/удаления.
    /// - Dependencies: `CommandEntry`.
    private func commandRow(_ command: CommandEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: command.isEnabled ? "terminal" : "terminal.slash")
                .interfaceFont(size: 12)
                .foregroundColor(command.isEnabled ? Color.mimo.textMuted : Color.mimo.textMuted.opacity(0.5))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("/\(command.name)")
                        .interfaceFont(size: 13, weight: .medium)
                        .foregroundColor(command.isEnabled ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                    if let label = command.frontmatterLabel {
                        Text(label).interfaceFont(size: 11).foregroundColor(Color.mimo.textMuted).lineLimit(1)
                    }
                    if command.description.isEmpty == false {
                        Text(command.description)
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textMuted)
                            .lineLimit(1)
                    }
                }
                if !command.isEnabled {
                    Text(L.t(AppLocalizationKey.locDisabled))
                        .interfaceFont(size: 10, weight: .medium)
                        .foregroundColor(Color.mimo.textMuted)
                }
            }
            Spacer()
            let insertion = ComposerCommandRequest.settingsAction(forCustom: command)
            Button(L.t(AppLocalizationKey.locInsertCommand)) {
                guard let current = ComposerCommandRequest.refreshedCustomSettingsAction(
                    offered: command, current: commands, isAvailable: {
                        guard let state = loadedCommandState, let home = loadedCommandHome else { return false }
                        return CommandFileManager.isAvailable(name: $0.name, path: $0.path,
                            homeDirectory: home, isEnabled: { !CommandFileManager.isDisabled($0, state: state) })
                    }) else {
                    appState.shellActionNotice = String(format: AppLocalization.string(.terminalCommandNotFound,
                        language: appState.appLanguage), "/" + command.name)
                    return
                }
                appState.requestComposerCommand(current)
            }
            .disabled(insertion == nil)
            Button(command.isEnabled ? L.t(AppLocalizationKey.locDisable) : L.t(AppLocalizationKey.locEnable)) {
                mutateCommandState {
                    guard let state = loadedCommandState, let home = loadedCommandHome,
                          CommandFileManager.isAvailable(name: command.name, path: command.path,
                            homeDirectory: home, isEnabled: { _ in true }) else {
                        throw CommandFileError.settingsUnavailable
                    }
                    try CommandFileManager.setEnabled(command.name, enabled: !command.isEnabled, state: state)
                }
            }
            .interfaceFont(size: 11)
            .buttonStyle(HandCursorButtonStyle())
            .foregroundColor(command.isEnabled ? Color.mimo.textSecondary : Color.mimo.success)

            Button(action: {
                guard let state = loadedCommandState, let home = loadedCommandHome else { return }
                editor = CommandEditorModel(existing: command, homeDirectory: home, commandState: state)
            }) {
                Image(systemName: "pencil").interfaceFont(size: 12).foregroundColor(Color.mimo.textSecondary)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locEdit))

            Button(action: {
                guard let state = loadedCommandState, let home = loadedCommandHome else { return }
                commandToDelete = OwnedCommandDeletion(entry: command, state: state, home: home)
            }) {
                Image(systemName: "trash").interfaceFont(size: 12).foregroundColor(Color.mimo.error)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locDelete))
        }
        .padding(12)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: перечитывает команды из файлов.
    /// - Dependencies: `CommandFileManager.load`.
    private func reload() {
        do {
            let state = appState.commandDisabledState, home = appState.registryHomeDirectory
            commands = try CommandFileManager.load(homeDirectory: home, state: state)
            loadedCommandState = state
            loadedCommandHome = home
            commandStateUnavailable = false
        } catch {
            commands = []
            loadedCommandState = nil
            loadedCommandHome = nil
            commandStateUnavailable = true
            AppLog.reportFailure("Load owned command settings", error: error)
        }
    }

    /// - Input: one user-requested command settings mutation.
    /// - Output: reloaded committed rows, or a visible unavailable state.
    /// - What: a database refusal cannot masquerade as a successful toggle/delete.
    /// - Dependencies: reload and the exact mutation.
    private func mutateCommandState(_ action: () throws -> Void) {
        do {
            try action()
            reload()
        } catch {
            commandStateUnavailable = true
            AppLog.reportFailure("Modify owned command settings", error: error)
        }
    }
}

/// Editor state for creating or editing a custom command.
package struct CommandEditorModel: Identifiable {
    package let id = UUID()
    package var existingName: String?
    package var name: String = ""
    package var description: String = ""
    package var template: String = ""
    package let isEditing: Bool
    package let homeDirectory: URL?
    package let commandState: OwnedCommandDisabledStateStore?

    package init(homeDirectory: URL? = nil, commandState: OwnedCommandDisabledStateStore? = nil) {
        isEditing = false
        self.homeDirectory = homeDirectory
        self.commandState = commandState
    }

    package init(existing: CommandEntry, homeDirectory: URL? = nil, commandState: OwnedCommandDisabledStateStore? = nil) {
        isEditing = true
        self.homeDirectory = homeDirectory
        self.commandState = commandState
        existingName = existing.name
        name = existing.name
        if let homeDirectory, let contents = CommandFileManager.editorContents(name: existing.name,
            path: existing.path, homeDirectory: homeDirectory) {
            description = contents.description
            template = contents.template
        }
    }
}

package struct CommandEditorSheet: View {
    package let model: CommandEditorModel
    package let onSaved: () -> Void
    package var homeDirectory: URL? = nil
    package var commandState: OwnedCommandDisabledStateStore? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var template = ""
    @State private var errorMessage: String?

    private var title: String {
        model.isEditing ? L.t(AppLocalizationKey.locEditCommand) : L.t(AppLocalizationKey.locAddCommand)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .interfaceFont(size: 18, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)

            VStack(alignment: .leading, spacing: 6) {
                Text(L.t(AppLocalizationKey.locCommandName))
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(Color.mimo.textSecondary)
                TextField("/name", text: $name)
                    .zcodeTextFieldStyle()
                    .accessibilityLabel(Text(verbatim: L.t(AppLocalizationKey.locCommandName)))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L.t(AppLocalizationKey.locDescriptionOptional))
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(Color.mimo.textSecondary)
                TextField(L.t(AppLocalizationKey.locDescriptionOptional), text: $description)
                    .zcodeTextFieldStyle()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L.t(AppLocalizationKey.locCommandTemplate))
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(Color.mimo.textSecondary)
                TextEditor(text: $template)
                    .accessibilityLabel(Text(verbatim: L.t(AppLocalizationKey.locCommandTemplate)))
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 180)
                    .padding(8)
                    .background(Color.mimo.surface)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(L.t(AppLocalizationKey.locCommandPlaceholdersHint))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
            }

            if let errorMessage {
                Text(errorMessage)
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.error)
            }

            HStack {
                Spacer()
                Button(L.t(AppLocalizationKey.locCancel)) { dismiss() }
                    .buttonStyle(.bordered)
                Button(L.t(AppLocalizationKey.locSave)) { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            name = model.name
            description = model.description
            template = model.template
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: валидирует имя/тело и сохраняет команду или показывает ошибку.
    /// - Dependencies: `CommandFileManager.sanitized`, `L.t`, `errorMessage`.
    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !CommandFileManager.sanitized(name: trimmedName).isEmpty else {
            errorMessage = L.t(AppLocalizationKey.locCommandBodyEmptyWarning)
            return
        }
        guard !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = L.t(AppLocalizationKey.locCommandBodyEmptyWarning)
            return
        }
        guard let homeDirectory, let commandState else {
            errorMessage = L.t(AppLocalizationKey.locCommandSettingsUnavailable)
            return
        }
        do {
            // A reset while this editor was open must not turn its old
            // settings owner into an implicit fresh permission.
            do { _ = try commandState.disabledCommandNames() }
            catch {
                AppLog.reportFailure("Save command for owned settings", error: error)
                errorMessage = L.t(AppLocalizationKey.locCommandSettingsUnavailable)
                return
            }
            if model.isEditing, let oldName = model.existingName {
                try CommandFileManager.update(from: oldName, name: trimmedName, description: description,
                    template: template, homeDirectory: homeDirectory, state: commandState)
            } else {
                try CommandFileManager.create(name: trimmedName, description: description,
                    template: template, homeDirectory: homeDirectory)
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
