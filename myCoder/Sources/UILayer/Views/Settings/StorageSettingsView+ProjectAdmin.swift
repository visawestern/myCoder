import SwiftUI
import AppKit

extension StorageSettingsView {
    private var projectRegistry: WindowProjectRegistry {
        WindowProjectRegistry(database: appState.databaseBridge)
    }

    package var projectsAdminSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L.t(AppLocalizationKey.locProjects))
                    .interfaceFont(size: 16, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer()
                Button(L.t(AppLocalizationKey.locStorageExportConfiguration)) {
                    exportAppConfiguration()
                }
                .interfaceFont(size: 11).buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                .help(L.t(AppLocalizationKey.locStorageExportConfiguration))
                Button(L.t(AppLocalizationKey.locStorageImportConfiguration)) {
                    importAppConfiguration()
                }
                .interfaceFont(size: 11).buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                .help(L.t(AppLocalizationKey.locStorageImportConfiguration))
                Button(L.t(AppLocalizationKey.locArchiveInactiveDays).replacingOccurrences(of: "{0}", with: "\(Int(archiveDays))")) {
                    mutateProjects { ProjectStorageAdmin.archiveAllInactive(days: Int(archiveDays), in: $0) }
                }
                .interfaceFont(size: 11).buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                .help(L.t(AppLocalizationKey.locBulkArchiveHelp))
                if orphanedCount > 0 {
                    Button(L.t(AppLocalizationKey.locRemoveOrphanedRecords)) {
                        showRemoveOrphansConfirmation = true
                    }
                    .interfaceFont(size: 11).buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.warning)
                    .help(L.t(AppLocalizationKey.locRemoveOrphanedRecordsHelp))
                }
            }
            // Quota warning (plan Раздел 8 п.50): inform, never block.
            if deletionInProgress {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView(value: deletionProgress)
                            .progressViewStyle(.linear)
                        Text(deletionProgressLabel.isEmpty ? L.t(AppLocalizationKey.locDeletingProjectData) : deletionProgressLabel)
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textSecondary)
                            .lineLimit(1)
                        Button(L.t(AppLocalizationKey.locCancelDeletion)) {
                            deletionCancelRequested = true
                            deletionCancellation?.cancel()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(deletionCancelRequested)
                        .help(L.t(AppLocalizationKey.locCancelDeletion))
                    }
                    Text(L.t(AppLocalizationKey.locProjectRegistryDeletionWarning))
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .padding(10)
                .background(Color.mimo.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            if quota.isOverQuota {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.t(AppLocalizationKey.locStorageQuotaExceeded))
                            .interfaceFont(size: 12, weight: .semibold)
                            .foregroundColor(Color.mimo.textPrimary)
                        Text(L.t(AppLocalizationKey.locQuotaWarning)
                            .replacingOccurrences(of: "{0}", with: quota.totalBytes.formatted(.byteCount(style: .file)))
                            .replacingOccurrences(of: "{1}", with: quota.thresholdBytes.formatted(.byteCount(style: .file)))
                            .replacingOccurrences(of: "{2}", with: quota.archivableBytes.formatted(.byteCount(style: .file))))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button(L.t(AppLocalizationKey.locArchiveInactive)) {
                        mutateProjects { ProjectStorageAdmin.archiveAllInactive(days: Int(archiveDays), in: $0) }
                    }
                    .interfaceFont(size: 11)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.mimo.warning)
                    .help(L.t(AppLocalizationKey.locArchiveInactive))
                }
                .padding(10)
                .background(Color.mimo.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            let active = projectAdminRows.filter { !$0.entry.isArchived }
                .sorted { $0.entry.lastOpenedAt > $1.entry.lastOpenedAt }
            let archived = projectAdminRows.filter { $0.entry.isArchived }
            let orphans = projectAdminRows.filter { !FileManager.default.fileExists(atPath: $0.entry.path) }
            if active.isEmpty && archived.isEmpty && orphans.isEmpty {
                Text(L.t(AppLocalizationKey.locProjectsRegisteredYet))
                    .interfaceFont(size: 12).foregroundColor(Color.mimo.textMuted)
            }
            ForEach(active) { row in
                projectRow(row, archived: false)
            }
            if !archived.isEmpty {
                Text(L.t(AppLocalizationKey.locArchived))
                    .interfaceFont(size: 11, weight: .semibold).foregroundColor(Color.mimo.textMuted)
                ForEach(archived) { row in
                    projectRow(row, archived: true)
                }
            }
            if !orphans.isEmpty {
                // Plan Раздел 8 п.31: registry entries whose path no longer exists
                // are shown explicitly, with "Find new path" (relink) or "Delete record".
                Text(L.t(AppLocalizationKey.locOrphanedPathMissing))
                    .interfaceFont(size: 11, weight: .semibold).foregroundColor(Color.mimo.warning)
                ForEach(orphans) { row in
                    orphanRow(row.entry)
                }
            }
        }
    }

    /// - Input: `entry` — запись реестра осиротевшего проекта.
    /// - Output: строка с предупреждением и действиями relink/remove.
    /// - What: показывает проект, каталог которого не найден.
    /// - Dependencies: `Color.mimo.warning`, `relinkProject`.
    package func orphanRow(_ entry: ProjectRegistryEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "questionmark.folder")
                .interfaceFont(size: 11).foregroundColor(Color.mimo.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).interfaceFont(size: 12, weight: .medium).foregroundColor(Color.mimo.textPrimary)
                Text(entry.path).interfaceFont(size: 10).foregroundColor(Color.mimo.warning).lineLimit(1)
            }
            Spacer()
            Button(L.t(AppLocalizationKey.locFindNewPath2)) { relinkProject(entry) }
                .interfaceFont(size: 11).buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                .help(L.t(AppLocalizationKey.locFindNewPath2))
            Button(action: {
                requestProjectDeletion(entry)
            }) {
                Image(systemName: "trash").interfaceFont(size: 11).foregroundColor(Color.mimo.error)
            }
            .disabled(deletionInProgress)
            .buttonStyle(HandCursorButtonStyle())
            .help(ProjectDeletionAlertControls.title(language: appState.appLanguage))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.mimo.warning.opacity(0.5), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// - Input: `entry`.
    /// - Output: нет.
    /// - What: открывает панель выбора каталога и привязывает проект к новому пути.
    /// - Dependencies: `NSOpenPanel`, `WindowProjectRegistry`.
    package func relinkProject(_ entry: ProjectRegistryEntry) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = L.t(AppLocalizationKey.locFindProjectFolder)
        panel.prompt = L.t(AppLocalizationKey.locRelink)
        let registry = projectRegistry
        Task { @MainActor in
            guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return }
            do {
                try registry.relink(id: entry.id, toNewPath: url.path)
                appState.refreshProjectRegistry()
                refreshStats()
            } catch {
                deletionNotice = ProjectDeletionOutcomeLogic.notice(
                    .failed("The project could not be re-linked: \(error.localizedDescription)")
                )
            }
        }

        }
    /// - Input: `entry`; `archived` — архивный ли проект.
    /// - Output: строка проекта с иконкой и меню действий.
    /// - What: показывает имя/путь и кнопки экспорта, архивации и удаления.
    /// - Dependencies: `ProjectRegistryEntry`.
    package func projectRow(_ row: WindowProjectRemoteTargetSettingsRow, archived: Bool) -> some View {
        let entry = row.entry
        return HStack(spacing: 8) {
            Image(systemName: archived ? "archivebox" : "folder")
                .interfaceFont(size: 11).foregroundColor(Color.mimo.textMuted)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).interfaceFont(size: 12, weight: .medium).foregroundColor(Color.mimo.textPrimary)
                Text(entry.path).interfaceFont(size: 10).foregroundColor(Color.mimo.textMuted).lineLimit(1)
            }
            Spacer()
            if archived {
                Button(L.t(AppLocalizationKey.locRestore)) { mutateProjects { ProjectRegistryLogic.restore(id: entry.id, in: $0) } }
                    .interfaceFont(size: 11).buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                    .help(L.t(AppLocalizationKey.locRestore))
            } else {
                Button(L.t(AppLocalizationKey.locArchive)) { mutateProjects { ProjectRegistryLogic.archive(id: entry.id, at: Date(), in: $0) } }
                    .interfaceFont(size: 11).buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.textSecondary)
                    .help(L.t(AppLocalizationKey.locArchive))
                ProjectRemoteTargetAdminLauncher(row: row,
                    database: { appState.databaseBridge }, language: { appState.appLanguage },
                    deletionInProgress: $deletionInProgress, editor: $remoteTargetEditor)
            }
            Button(action: {
                requestProjectDeletion(entry)
            }) {
                Image(systemName: "trash").interfaceFont(size: 11).foregroundColor(Color.mimo.error)
            }
            .disabled(deletionInProgress)
            .buttonStyle(HandCursorButtonStyle())
            .help(ProjectDeletionAlertControls.title(language: appState.appLanguage))

            Button(action: {
                if appState.vacuumProject(path: entry.path) { refreshStats() }
            }) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .interfaceFont(size: 11).foregroundColor(Color.mimo.brand)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locCompressProjectHelp))

            Button(action: { exportProjectBackup(entry) }) {
                Image(systemName: "square.and.arrow.up")
                    .interfaceFont(size: 11).foregroundColor(Color.mimo.brand)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locExportBackupHelp))

            Button(action: { importProjectBackup(entry) }) {
                Image(systemName: "square.and.arrow.down")
                    .interfaceFont(size: 11).foregroundColor(Color.mimo.brand)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locRestoreBackupHelp))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.mimo.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// - Input: `entry`.
    /// - Output: нет.
    /// - What: открывает save-панель и пишет архив проекта.
    /// - Dependencies: `ProjectBackupLogic.plan`, `NSSavePanel`.
    package func exportProjectBackup(_ entry: ProjectRegistryEntry) {
        let plan = ProjectBackupLogic.plan(projectPath: entry.path)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = plan.archiveName
        panel.canCreateDirectories = true
        panel.prompt = L.t(AppLocalizationKey.locExportBackupPrompt)
        Task { @MainActor in
            guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return }
            if ProjectBackupLogic.export(projectPath: entry.path, to: url) {
                refreshStats()
            }
        }

        }
    /// - Input: нет.
    /// - Output: нет.
    /// - What: открывает save-панель и экспортирует конфигурацию приложения.
    /// - Dependencies: `WindowProjectRegistry`, `NSSavePanel`, `L.t`.
    package func exportAppConfiguration() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mycoder-app-configuration.json"
        panel.canCreateDirectories = true
        panel.prompt = L.t("Export")
        let registry = projectRegistry
        let defaults = appState.defaults
        Task { @MainActor in
            guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return }
            let succeeded = registry.exportConfiguration(defaults: defaults, to: url)
            appConfigurationNotice = AppConfigurationTransferLogic.notice(
                operation: .export,
                succeeded: succeeded
            )
        }

        }
    /// - Input: нет.
    /// - Output: нет.
    /// - What: открывает панель выбора файла и запускает импорт конфигурации.
    /// - Dependencies: `NSOpenPanel`, `performAppConfigurationImport`.
    package func importAppConfiguration() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.prompt = L.t("Import")
        Task { @MainActor in
            guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return }
            guard AppConfigurationTransferLogic.importRequiresConfirmation else {
                performAppConfigurationImport(from: url)
                return
            }
            pendingAppConfigurationImportURL = url
        }

        }
    /// - Input: `url`.
    /// - Output: нет.
    /// - What: импортирует конфигурацию и показывает итог/ошибку.
    /// - Dependencies: `WindowProjectRegistry`, `appState.defaults`.
    package func performAppConfigurationImport(from url: URL) {
        let succeeded = projectRegistry.importConfiguration(from: url, defaults: appState.defaults)
        appConfigurationNotice = AppConfigurationTransferLogic.notice(
            operation: .import,
            succeeded: succeeded
        )
        guard succeeded else { return }
        appState.settings = AppSettings.load(from: appState.defaults)
        appState.refreshProjectRegistry()
        refreshStats()
    }

    /// - Input: `entry`.
    /// - Output: нет.
    /// - What: открывает панель выбора архива и импортирует его в проект.
    /// - Dependencies: `NSOpenPanel`, `ProjectBackupLogic`.
    package func importProjectBackup(_ entry: ProjectRegistryEntry) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        panel.prompt = L.t(AppLocalizationKey.locRestoreBackupPrompt)
        Task { @MainActor in
            guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return }
            if ProjectBackupLogic.importBackup(from: url, projectPath: entry.path) {
                refreshStats()
            }
        }

        }
    /// - Input: нет.
    /// - Output: нет.
    /// - What: перечитывает реестр проектов.
    /// - Dependencies: `WindowProjectRegistry`.
    package func loadProjectEntries() {
        projectAdminRows = WindowProjectRemoteTargetSettingsRow.load(database: appState.databaseBridge)
    }

    /// - Input: преобразователь списка записей.
    /// - Output: нет.
    /// - What: применяет transform, аудитирует изменение и сохраняет реестр.
    /// - Dependencies: `WindowProjectRegistry`.
    package func mutateProjects(_ transform: ([ProjectRegistryEntry]) -> [ProjectRegistryEntry]) {
        let registry = projectRegistry
        let before = registry.entries()
        let updated = transform(before)
        // Audit every registry mutation (plan Раздел 8 п.46) so destructive
        // operations are reconstructable later.
        if updated != before {
            let added = updated.filter { e in !before.contains { $0.id == e.id } }
            let removed = before.filter { e in !updated.contains { $0.id == e.id } }
            if !added.isEmpty {
                try? StorageAuditLog.append(action: "registry.add", detail: added.map(\.path).joined(separator: ", "), homeDirectory: home)
            }
            if !removed.isEmpty {
                try? StorageAuditLog.append(action: "registry.remove", detail: removed.map(\.path).joined(separator: ", "), homeDirectory: home)
            }
        }
        do {
            try registry.replace(updated)
        } catch {
            deletionNotice = ProjectDeletionOutcomeLogic.notice(
                .failed("The project list could not be saved: \(error.localizedDescription)")
            )
            return
        }
        loadProjectEntries()
        appState.refreshProjectRegistry()
    }

    /// - Input: Entry displayed in the project list.
    /// - Output: Alert with immutable registry and connection identity.
    /// - What: Capture stable ownership before displaying Yes/No, with no storage writes.
    /// - Dependencies: ProjectNamespaceTransfer, appState.databaseBridge.
    package func requestProjectDeletion(_ entry: ProjectRegistryEntry) {
        guard !deletionInProgress, projectDeletionAdmission.pending == nil else { return }
        let bridge = appState.databaseBridge
        do {
            try projectDeletionAdmission.request(
                entry, database: bridge.db, homeDirectory: bridge.projectHomeDirectory
            )
        } catch {
            deletionNotice = ProjectDeletionOutcomeLogic.notice(.failed(error.localizedDescription))
        }
    }

    /// - Input: Target captured by the confirmation dialog, before it was shown.
    /// - Output: Async storage operation and progress.
    /// - What: Execute only the approved target; do not derive a newer target after Yes.
    /// - Dependencies: ProjectDeletionExecutor, ProjectDeletionProgress.
    package func deleteProject(_ target: ProjectNamespaceTransfer.DeletionTarget) {
        guard !deletionInProgress else { return }
        deletionInProgress = true
        deletionProgress = 0
        deletionProgressLabel = "Preparing deletion…"
        deletionCancelRequested = false
        let cancellation = ProjectDeletionCancellation()
        let progress = ProjectDeletionProgress()
        deletionCancellation = cancellation
        let database = appState.databaseBridge.db

        deletionTask = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                Self.executeProjectDeletion(
                    target: target, database: database,
                    cancellation: cancellation,
                    progress: progress
                )
            }
            while !progress.snapshot.finished {
                self.publishDeletionProgress(progress.snapshot)
                do {
                    try await Task.sleep(nanoseconds: 75_000_000)
                } catch {
                    cancellation.cancel()
                    break
                }
            }
            if Task.isCancelled { cancellation.cancel() }
            let outcome = await worker.value
            self.publishDeletionProgress(progress.snapshot)
            self.finishProjectDeletion(target: target, outcome: outcome, database: database)
        }
    }

    /// - Input: Captured project and database, cancellation and progress.
    /// - Output: Result of the backup and exact project removal.
    /// - What: Delegate storage changes to the confirmed project executor.
    /// - Dependencies: ProjectDeletionExecutor, ProjectDeletionProgress.
    nonisolated private static func executeProjectDeletion(
        target: ProjectNamespaceTransfer.DeletionTarget, database: DatabaseManager,
        cancellation: ProjectDeletionCancellation, progress: ProjectDeletionProgress
    ) -> ProjectDeletionOutcomeLogic.Outcome {
        defer { progress.finish() }
        let outcome = ProjectDeletionExecutor.execute(
            target: target, database: database,
            shouldCancel: { cancellation.isCancelled },
            onProgress: { done, total in progress.update(completed: done, total: total) }
        )
        if outcome == .completed {
            // Audit logging is best-effort after the storage transaction commits.
            try? StorageAuditLog.append(action: "project.delete", detail: "path=\(target.path)",
                                       homeDirectory: target.homeDirectory)
        }
        return outcome
    }

    /// - Input: Current deletion progress.
    /// - Output: The settings progress bar and label.
    /// - What: Display bounded progress for the selected project.
    /// - Dependencies: ProjectDeletionProgress.Snapshot.
    package func publishDeletionProgress(_ snapshot: ProjectDeletionProgress.Snapshot) {
        let fraction = snapshot.total > 0
            ? min(1, max(0, Double(snapshot.completed) / Double(snapshot.total)))
            : 0
        deletionProgress = fraction
        deletionProgressLabel = snapshot.total > 0
            ? "\(snapshot.completed)/\(snapshot.total) items"
            : "Preparing deletion…"
    }

    /// - Input: Exact original target, completed outcome and original app database.
    /// - Output: Refreshed state for the owning window, without rewriting the registry.
    /// - What: Show the result of deletion and clear old navigation only in its original scope.
    /// - Dependencies: ProjectDeletionOutcomeLogic, appState.databaseBridge.
    package func finishProjectDeletion(
        target: ProjectNamespaceTransfer.DeletionTarget,
        outcome: ProjectDeletionOutcomeLogic.Outcome,
        database: DatabaseManager
    ) {
        deletionInProgress = false
        deletionCancellation = nil
        deletionTask = nil
        guard appState.databaseBridge.db === database else { return }
        guard outcome == .completed else {
            deletionNotice = ProjectDeletionOutcomeLogic.notice(outcome)
            return
        }

        loadProjectEntries()
        guard confirmedRegistrationStillAbsent(target, database: database) else { return }
        appState.refreshProjectRegistry()
        if let selectedPath = appState.selectedWorkspace?.path,
           selectedPath.utf8.elementsEqual(target.path.utf8),
           confirmedRegistrationStillAbsent(target, database: database) {
            appState.clearNavigationHistory()
            appState.selectedWorkspace = nil
        }
        refreshStats()
    }

    /// - Input: Removed confirmation target and the database captured at execution.
    /// - Output: True only if the original registration is currently absent in the same generation.
    /// - What: Deny stale completion even when reading the current registry fails.
    /// - Dependencies: ProjectNamespaceTransfer.
    private func confirmedRegistrationStillAbsent(
        _ target: ProjectNamespaceTransfer.DeletionTarget, database: DatabaseManager
    ) -> Bool {
        guard appState.databaseBridge.db === database else { return false }
        do {
            return try ProjectNamespaceTransfer.isDeletedRegistrationStillAbsent(target, database: database)
        } catch {
            AppLog.append("Project removal presentation could not be refreshed: \(error)")
            return false
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: обновляет статистику хранилища, бэкапы миграций и список проектов.
    /// - Dependencies: `appState.loadStorageStats`, `MigrationBackupRetentionLogic`, `loadProjectEntries`.
    package func refreshStats() {
        stats = appState.loadStorageStats()
        migrationBackups = MigrationBackupRetentionLogic.backups(
            in: MyCoderPaths.appDir(homeDirectory: FileManager.default.homeDirectoryForCurrentUser))
        loadProjectEntries()
        // Recompute the quota against the 2GB informational threshold (п.50).
        quota = ProjectStorageAdmin.quotaStatus(
            projects: projectEntries,
            thresholdBytes: 2_000_000_000,
            inactiveDays: Int(archiveDays)
        )
    }
}
