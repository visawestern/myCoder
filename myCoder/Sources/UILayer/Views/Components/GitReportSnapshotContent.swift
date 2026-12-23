import SwiftUI

/// Passive presentation of the current Git report. No repository is opened,
/// no changes are attributed to this turn, and no revision status is inferred.
package struct GitReportSnapshotContent: View {
    package let details: RightPanelGitPresentation
    package let language: AppLanguage

    package var body: some View {
        let labels = ReportedFilePathLabels.labels(for: details.files.map(\.path))
        Group {
            HStack(spacing: 8) {
                Image(systemName: RightPanelLayout.changesIcon)
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textMuted)
                Text(AppLocalization.string(forEnglish: "Reported Git diff", language: language))
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer()

                if details.hasChanges {
                    HStack(spacing: 8) {
                        Text("+\(details.additions)")
                            .interfaceFont(size: 12, weight: .medium)
                            .foregroundColor(Color.mimo.success)
                        Text("-\(details.deletions)")
                            .interfaceFont(size: 12, weight: .medium)
                            .foregroundColor(Color.mimo.error)
                    }
                }
            }

            if let notice = details.evidenceScope.notice {
                Text(AppLocalization.string(forEnglish: notice, language: language))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AppLocalization.string(
                forEnglish: RightPanelGitPresentation.provenanceNotice, language: language))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !details.files.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(details.files, id: \.path) { file in
                            let label = labels[file.path] ?? "…"
                            HStack(spacing: 6) {
                                Text(verbatim: label)
                                    .interfaceFont(size: 11, design: .monospaced)
                                    .foregroundColor(Color.mimo.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(Text(verbatim: label))
                                Spacer()
                                if file.additions > 0 {
                                    Text("+\(file.additions)")
                                        .interfaceFont(size: 10, weight: .medium)
                                        .foregroundColor(Color.mimo.success)
                                }
                                if file.deletions > 0 {
                                    Text("-\(file.deletions)")
                                        .interfaceFont(size: 10, weight: .medium)
                                        .foregroundColor(Color.mimo.error)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 100)
            }
        }
    }
}
