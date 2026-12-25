import Foundation
import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Values declared by the storage screen; no path resolution, mutation or
/// preference lookup. The same projection serves the mounted rows and pure tests.
package struct StorageMaintenancePresentation {
    package let stats: StorageStats
    package let bulkDeletionSummary: BulkChatDeletionSummary?
    package let resetObservation: StorageResetObservation
    package let language: AppLanguage

    package init(stats: StorageStats, bulkDeletionSummary: BulkChatDeletionSummary?,
                 resetObservation: StorageResetObservation, language: AppLanguage) {
        self.stats = stats
        self.bulkDeletionSummary = bulkDeletionSummary
        self.resetObservation = resetObservation
        self.language = language
    }

    package struct Stat {
        package let title: String
        package let value: String
        package let icon: String
    }

    /// - Input: ключ AppLocalizationKey и язык текущего представления.
    /// - Output: локализованная строка настройки.
    /// - What: получает подпись по ключу на выбранном языке.
    /// - Dependencies: AppLocalization.
    package func text(_ key: AppLocalizationKey) -> String {
        AppLocalization.string(key, language: language)
    }

    package var sizeStats: [Stat] {
        [
            Stat(title: text(.locDatabase), value: stats.databaseSizeFormatted, icon: "externaldrive"),
            Stat(title: text(.locSnapshots), value: stats.snapshotSizeFormatted, icon: "clock.arrow.circlepath"),
            Stat(title: text(.locTotal), value: stats.totalSizeFormatted, icon: "externaldrive.fill")
        ]
    }

    package var countStats: [Stat] {
        [
            Stat(title: text(.locMessages), value: String(stats.messageCount), icon: "message"),
            Stat(title: text(.locActiveChats), value: String(stats.totalActiveSessions), icon: "bubble.left"),
            Stat(title: text(.locArchived), value: String(stats.totalArchivedSessions), icon: "archivebox")
        ]
    }

    package var bulkStatusText: String? { bulkDeletionSummary?.statusText(language: language) }
    package var bulkStatusIsFailure: Bool { (bulkDeletionSummary?.failedScopes ?? 0) > 0 }
    package var resetWarning: String? {
        resetObservation.isIncomplete ? text(.resetStorageIncomplete) : nil
    }
}

/// Explicit colors let a mounted fragment be composed without loading the
/// process theme or changing global appearance. Only the real parent uses
/// current; synthetic fixtures pass their own values.
package struct StorageMaintenancePalette {
    package let textPrimary: Color
    package let textSecondary: Color
    package let textMuted: Color
    package let success: Color
    package let error: Color
    package let brand: Color

    package init(textPrimary: Color, textSecondary: Color, textMuted: Color,
                 success: Color, error: Color, brand: Color) {
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
        self.success = success
        self.error = error
        self.brand = brand
    }

    package static var current: StorageMaintenancePalette {
        StorageMaintenancePalette(
            textPrimary: Color.mimo.textPrimary, textSecondary: Color.mimo.textSecondary,
            textMuted: Color.mimo.textMuted, success: Color.mimo.success,
            error: Color.mimo.error, brand: Color.mimo.brand
        )
    }
}

package enum StorageMaintenanceRequest: Equatable {
    case deleteOlder
    case deleteArchived
    case vacuum
    case reset(StorageResetScope)
}

/// The exact rows rendered inside the real Storage settings statistics card.
package struct StorageUsageContent: View {
    package let presentation: StorageMaintenancePresentation
    package let palette: StorageMaintenancePalette

    package init(presentation: StorageMaintenancePresentation, palette: StorageMaintenancePalette) {
        self.presentation = presentation
        self.palette = palette
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(presentation.text(.locUsage))
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            statRow(presentation.sizeStats)
            Divider()
            statRow(presentation.countStats)
            if !presentation.stats.sessionCountsByProject.isEmpty {
                Divider()
                Text(presentation.text(.locPerProject))
                    .interfaceFont(size: 11, weight: .medium)
                    .foregroundColor(palette.textMuted)
                ForEach(presentation.stats.sessionCountsByProject, id: \.projectId) { item in
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .interfaceFont(size: 10)
                            .foregroundColor(palette.textMuted)
                        Text(item.projectId)
                            .interfaceFont(size: 11, design: .monospaced)
                            .lineLimit(1)
                            .foregroundColor(palette.textSecondary)
                        Spacer()
                        Text(String(format: presentation.text(.locActiveCount), item.active))
                            .interfaceFont(size: 10)
                            .foregroundColor(palette.success)
                        Text(String(format: presentation.text(.locArchivedCount), item.archived))
                            .interfaceFont(size: 10)
                            .foregroundColor(palette.textMuted)
                    }
                }
            }
        }
        .padding(4)
    }

    /// - Input: either the size or count row.
    /// - Output: the same spacing, icons and titles as the storage card.
    /// - What: renders a supplied value without querying the storage owner.
    /// - Dependencies: StorageStatView.
    private func statRow(_ stats: [StorageMaintenancePresentation.Stat]) -> some View {
        HStack(spacing: 16) {
            ForEach(stats, id: \.icon) { stat in
                StorageStatView(title: stat.title, value: stat.value, icon: stat.icon,
                                textPrimary: palette.textPrimary, textMuted: palette.textMuted)
            }
        }
    }
}

/// Production storage controls, accepting a passive snapshot and requests to
/// their owner. This view never confirms a deletion or opens a database.
@MainActor
package struct StorageCleanupContent: View {
    package let presentation: StorageMaintenancePresentation
    package let palette: StorageMaintenancePalette
    @Binding package var deleteDays: Double
    package let onRequest: @MainActor (StorageMaintenanceRequest) -> Void

    package init(presentation: StorageMaintenancePresentation, palette: StorageMaintenancePalette,
                 deleteDays: Binding<Double>, onRequest: @escaping @MainActor (StorageMaintenanceRequest) -> Void) {
        self.presentation = presentation
        self.palette = palette
        self._deleteDays = deleteDays
        self.onRequest = onRequest
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(presentation.text(.locCleanup))
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(palette.textPrimary)

            deleteOlderRow

            Divider()

            Button(presentation.text(.deleteAllArchivedChats)) {
                onRequest(.deleteArchived)
            }
            .buttonStyle(HandCursorButtonStyle())
            .foregroundColor(palette.error)
            .interfaceFont(size: 12)
            .help(presentation.text(.deleteAllArchivedChats))

            if let status = presentation.bulkStatusText {
                Text(status)
                    .interfaceFont(size: 12)
                    .foregroundColor(presentation.bulkStatusIsFailure ? palette.error : palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Button(presentation.text(.compressDatabase)) {
                onRequest(.vacuum)
            }
            .buttonStyle(HandCursorButtonStyle())
            .foregroundColor(palette.brand)
            .interfaceFont(size: 12)
            .help(presentation.text(.compressDatabase))

            Divider()

            resetControls
        }
        .padding(4)
    }

    private var deleteOlderRow: some View {
        HStack(spacing: 8) {
            Text(presentation.text(.locDeleteChatsOlderThan))
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
            Picker("", selection: $deleteDays) {
                Text(presentation.text(.locDays3)).tag(7.0)
                Text(presentation.text(.locDays2)).tag(30.0)
                Text(presentation.text(.locDays4)).tag(90.0)
                Text(presentation.text(.loc180Days)).tag(180.0)
                Text(presentation.text(.locYear)).tag(365.0)
            }
            .pickerStyle(.menu)
            .frame(width: 120)
            .accessibilityLabel(Text(verbatim: presentation.text(.locDeleteChatsOlderThan)))

            Button(presentation.text(.locDelete), role: .destructive) {
                onRequest(.deleteOlder)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(presentation.text(.locDeleteChatsOlderThan))
        }
    }

    private var resetControls: some View {
        // Cache and permanent database reset stay separate requests.
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 12) {
                Text(presentation.text(.resetStorageTitle))
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(palette.textPrimary)
                Button(presentation.text(.resetAppCache)) {
                    onRequest(.reset(.appCacheOnly))
                }
                .buttonStyle(HandCursorButtonStyle())
                .foregroundColor(palette.textPrimary)
                .interfaceFont(size: 12)
                .help(presentation.text(.resetAppCacheWarning))

                Button {
                    onRequest(.reset(.fullDatabase))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(presentation.text(.resetFullDatabase))
                    }
                }
                .buttonStyle(.bordered)
                .tint(palette.error)
                .controlSize(.small)
                .help(presentation.text(.resetFullDatabaseWarning))
                if let warning = presentation.resetWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .interfaceFont(size: 12)
                        .foregroundColor(palette.error)
                }
            }
        }
    }
}
