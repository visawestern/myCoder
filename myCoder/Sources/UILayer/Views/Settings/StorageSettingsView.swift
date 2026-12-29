import SwiftUI

package struct StorageSettingsView: View {
    @EnvironmentObject package var appState: AppState
    @State package var stats = StorageStats(databaseSize: 0, snapshotSize: 0, messageCount: 0, sessionCountsByProject: [])
    // Round 12: two distinct confirmations — one for "delete older than N days"
    // and one for "delete all archived chats". They used to share the same
    // alert, which crashed / ran the wrong action (P2).
    @State package var showDeleteOlderConfirmation = false
    @State package var showDeleteArchivedConfirmation = false
    @State package var bulkDeletionSummary: BulkChatDeletionSummary?
    @State package var showRemoveOrphansConfirmation = false
    @State package var showResetConfirmation = false
    @State package var pendingResetScope: StorageResetScope = .appCacheOnly
    @State package var archiveDays: Double = 7
    @State package var deleteDays: Double = 30
    @State package var projectEntries: [ProjectRegistryEntry] = []
    @State package var projectDeletionAdmission = ProjectDeletionAdmission()
    // Quota status (plan Раздел 8 п.50): informative warning when the sum of all
    // per-project DBs crosses the threshold — never blocks, always suggests.
    @State package var quota = ProjectStorageAdmin.StorageQuotaStatus(
        totalBytes: 0, thresholdBytes: 0, archivableBytes: 0, archivedBytes: 0
    )
    @State package var deletionInProgress = false
    @State package var deletionProgress = 0.0
    @State package var deletionProgressLabel = ""
    @State package var deletionCancelRequested = false
    @State package var deletionCancellation: ProjectDeletionCancellation?
    @State package var deletionTask: Task<Void, Never>?
    @State package var deletionNotice: ProjectDeletionOutcomeLogic.Notice?
    @State package var pendingAppConfigurationImportURL: URL?
    @State package var appConfigurationNotice: AppConfigurationTransferLogic.Notice?
    /// Бэкапы миграций БД (книга, п. 5.4): видны и удаляются вручную.
    @State package var migrationBackups: [MigrationBackup] = []
    
    package var body: some View {
        let deletionPresentation = projectDeletionAdmission.pending
        VStack(alignment: .leading, spacing: 24) {
            Text(L.t(AppLocalizationKey.locStorageDatabase))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)

            // Per-project administration (plan Раздел 8 Блок 3 п.21-24)
            projectsAdminSection

            // Statistics card
            SettingsCard {
                StorageUsageContent(presentation: maintenancePresentation, palette: .current)
            }

            // Резервные копии миграций сохраняются до явного удаления.
            // Автоматическая очистка ждёт надёжной отметки о первом запуске.
            if !migrationBackups.isEmpty {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L.t("Database migration backups"))
                            .interfaceFont(size: 13, weight: .semibold)
                            .foregroundColor(Color.mimo.textPrimary)
                        Text(L.t(AppLocalizationKey.locMigrationBackupsKept))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textSecondary)
                        ForEach(migrationBackups, id: \.name) { backup in
                            HStack(spacing: 8) {
                                Image(systemName: "archivebox")
                                    .interfaceFont(size: 10)
                                    .foregroundColor(Color.mimo.textMuted)
                                Text(backup.name)
                                    .interfaceFont(size: 11, design: .monospaced)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(ByteCountFormatter.string(
                                    fromByteCount: Int64(backup.bytes), countStyle: .file))
                                    .interfaceFont(size: 10)
                                    .foregroundColor(Color.mimo.textMuted)
                                Button(L.t("Move to Trash")) {
                                    try? FileManager.default.trashItem(at: backup.url, resultingItemURL: nil)
                                    refreshStats()
                                }
                                .buttonStyle(HandCursorButtonStyle())
                                .interfaceFont(size: 10)
                            }
                        }
                    }
                    .padding(4)
                }
            }
            
            // Auto-archive card
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L.t(AppLocalizationKey.locAutoarchive))
                        .interfaceFont(size: 13, weight: .semibold)
                        .foregroundColor(Color.mimo.textPrimary)
                    
                    Text(L.t(AppLocalizationKey.locInactiveChatsAreAutomaticallyArchivedAfterTheSe))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textSecondary)
                    
                    HStack(spacing: 8) {
                        Text(L.t(AppLocalizationKey.locArchiveAfter))
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.textSecondary)
                        Picker("", selection: $archiveDays) {
                            Text(L.t(AppLocalizationKey.locDays1)).tag(3.0)
                            Text(L.t(AppLocalizationKey.locDays3)).tag(7.0)
                            Text(L.t(AppLocalizationKey.locDays)).tag(14.0)
                            Text(L.t(AppLocalizationKey.locDays2)).tag(30.0)
                            Text(L.t(AppLocalizationKey.locDays4)).tag(90.0)
                        }
                        .pickerStyle(.menu)
                        .frame(width: 120)
                        .accessibilityLabel(Text(verbatim: L.t(AppLocalizationKey.locArchiveAfter)))
                        
                        Button(L.t(AppLocalizationKey.locArchiveNow)) {
                            appState.archiveOldSessions(days: Int(archiveDays))
                            refreshStats()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(L.t(AppLocalizationKey.locArchiveNow))
                    }
                }
                .padding(4)
            }
            
            // Cleanup card; only the root owns confirmation and storage actions.
            SettingsCard {
                StorageCleanupContent(
                    presentation: maintenancePresentation, palette: .current, deleteDays: $deleteDays,
                    onRequest: maintenanceRequested
                )
            }
            .alert(L.t(AppLocalizationKey.locAlertDeleteOldChats), isPresented: $showDeleteOlderConfirmation) {
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
                Button(L.t(AppLocalizationKey.locDelete), role: .destructive) {
                    bulkDeletionSummary = appState.deleteSessionsOlderThan(days: Int(deleteDays))
                    refreshStats()
                }
            } message: {
                Text(L.t(AppLocalizationKey.locDeleteChatsConfirmMessage).replacingOccurrences(of: "%d", with: "\(Int(deleteDays))"))
            }
            .alert(L.t(AppLocalizationKey.locAlertDeleteArchivedChats), isPresented: $showDeleteArchivedConfirmation) {
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
                Button(L.t(AppLocalizationKey.locDelete), role: .destructive) {
                    bulkDeletionSummary = appState.deleteArchivedSessions()
                    refreshStats()
                }
            } message: {
                Text(L.t(AppLocalizationKey.locThisWillPermanentlyDeleteAllArchivedChatsAndThe))
            }
            .alert(L.t(AppLocalizationKey.locAlertRemoveOrphanedRecords), isPresented: $showRemoveOrphansConfirmation) {
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
                Button(L.t(AppLocalizationKey.locRemoveOrphanedRecords), role: .destructive) {
                    mutateProjects { ProjectRegistryLogic.removingOrphaned($0) }
                    refreshStats()
                }
            } message: {
                Text(L.t(AppLocalizationKey.locRemoveOrphanedRecordsMessage)
                    .replacingOccurrences(of: "{0}", with: "\(orphanedCount)"))
            }
            .alert(resetAlertTitle, isPresented: $showResetConfirmation) {
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
                Button(L.t(AppLocalizationKey.locResetButton), role: pendingResetScope == .fullDatabase ? .destructive : nil) {
                    appState.resetStorage(
                        scope: pendingResetScope,
                        projectPaths: projectEntries.map(\.path)
                    )
                    if pendingResetScope == .fullDatabase {
                        refreshStats()
                    }
                }
            } message: {
                Text(resetAlertMessage)
            }
            .alert(
                L.t(AppLocalizationKey.locReplaceAppConfiguration),
                isPresented: Binding(
                    get: { pendingAppConfigurationImportURL != nil },
                    set: { if !$0 { pendingAppConfigurationImportURL = nil } }
                )
            ) {
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {
                    pendingAppConfigurationImportURL = nil
                }
                Button(L.t(AppLocalizationKey.locStorageImportReplace), role: .destructive) {
                    guard let url = pendingAppConfigurationImportURL else { return }
                    pendingAppConfigurationImportURL = nil
                    performAppConfigurationImport(from: url)
                }
            } message: {
                Text(L.t(AppLocalizationKey.locStorageImportWarning))
            }
            .alert(
                L.t(AppLocalizationKey.locAlertDeleteProject),
                isPresented: Binding(
                    get: { deletionPresentation.map { projectDeletionAdmission.isCurrent($0) } ?? false },
                    set: { presented in
                        if !presented, let deletionPresentation {
                            projectDeletionAdmission.resolve(deletionPresentation, decision: .dismiss)
                        }
                    }
                ),
                presenting: deletionPresentation
            ) { presentation in
                Button(L.t(AppLocalizationKey.locNo), role: .cancel) {
                    projectDeletionAdmission.resolve(presentation, decision: .no)
                }
                Button(L.t(AppLocalizationKey.locYes), role: .destructive) {
                    // Only the outstanding alert's own Yes may dispatch storage.
                    if let target = projectDeletionAdmission.resolve(presentation, decision: .yes) {
                        deleteProject(target)
                    }
                }
            } message: { presentation in
                Text(verbatim: ProjectDeleteConfirmation.deletionDescription(
                    projectPath: presentation.target.path, language: appState.appLanguage
                ))
            }
            .alert(
                appConfigurationNotice?.title ?? "",
                isPresented: Binding(
                    get: { appConfigurationNotice != nil },
                    set: { if !$0 { appConfigurationNotice = nil } }
                )
            ) {
                Button(L.t(AppLocalizationKey.locOK)) {
                    appConfigurationNotice = nil
                }
            } message: {
                Text(appConfigurationNotice?.message ?? "")
            }
            .alert(
                deletionNotice?.title ?? "",
                isPresented: Binding(
                    get: { deletionNotice != nil },
                    set: { if !$0 { deletionNotice = nil } }
                )
            ) {
                Button(L.t(AppLocalizationKey.locOK)) {
                    deletionNotice = nil
                }
            } message: {
                Text(deletionNotice?.message ?? "")
            }
        }
        .onAppear(perform: refreshStats)
        .onDisappear {
            deletionCancellation?.cancel()
            deletionTask?.cancel()
        }
    }

    private var maintenancePresentation: StorageMaintenancePresentation {
        StorageMaintenancePresentation(
            stats: stats, bulkDeletionSummary: bulkDeletionSummary,
            resetObservation: appState.presentation.storageResetObservation, language: appState.appLanguage
        )
    }

    /// - Input: a request made by the corresponding storage control.
    /// - Output: the existing confirmation or compaction action is invoked.
    /// - What: preserves the previous root handlers; the presentation has no database owner.
    /// - Dependencies: AppState.vacuumDatabase, refreshStats.
    private func maintenanceRequested(_ request: StorageMaintenanceRequest) {
        switch request {
        case .deleteOlder:
            showDeleteOlderConfirmation = true
        case .deleteArchived:
            showDeleteArchivedConfirmation = true
        case .vacuum:
            appState.vacuumDatabase()
            refreshStats()
        case .reset(let scope):
            pendingResetScope = scope
            showResetConfirmation = true
        }
    }

    package var resetAlertTitle: String {
        switch pendingResetScope {
        case .appCacheOnly:
            return AppLocalization.string(.resetAppCacheConfirmTitle, language: appState.appLanguage)
        case .fullDatabase:
            return AppLocalization.string(.resetFullDatabaseConfirmTitle, language: appState.appLanguage)
        }
    }

    package var resetAlertMessage: String {
        if pendingResetScope == .appCacheOnly {
            return AppLocalization.string(.resetAppCacheWarning, language: appState.appLanguage)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let plan = StorageResetLogic.plan(
            for: pendingResetScope,
            homeDirectory: home,
            projectPaths: projectEntries.map(\.path)
        )
        let warning = AppLocalization.string(.resetFullDatabaseWarning, language: appState.appLanguage)
        let heading = AppLocalization.string(.resetPlanPathsTitle, language: appState.appLanguage)
        return warning + "\n\n" + heading + "\n" + StorageResetLogic.summary(for: plan)
    }
    
    package var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    package var orphanedCount: Int {
        ProjectRegistryLogic.orphaned(projectEntries).count
    }


}
package struct StorageStatView: View {
    package let title: String
    package let value: String
    package let icon: String
    private let explicitTextColors: (primary: Color, muted: Color)?

    package init(title: String, value: String, icon: String) {
        self.title = title
        self.value = value
        self.icon = icon
        self.explicitTextColors = nil
    }

    package init(title: String, value: String, icon: String, textPrimary: Color, textMuted: Color) {
        self.title = title
        self.value = value
        self.icon = icon
        self.explicitTextColors = (textPrimary, textMuted)
    }

    private var textPrimary: Color { explicitTextColors?.primary ?? Color.mimo.textPrimary }
    private var textMuted: Color { explicitTextColors?.muted ?? Color.mimo.textMuted }

    package var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .interfaceFont(size: 12)
                .foregroundColor(textMuted)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .interfaceFont(size: 13, weight: .semibold)
                    .foregroundColor(textPrimary)
                Text(title)
                    .interfaceFont(size: 10)
                    .foregroundColor(textMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
