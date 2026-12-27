import SwiftUI
import MyCoderServices
import MyCoderStorage

/// Scoped to the journal visit that supplied the rows. Reading the journal alone
/// never launches Git. Both the button and the delivery recheck the live owner.
@MainActor
struct PassiveRecordedRevisionControl: View {
    let journal: PassiveRecordedFileJournal
    let labels: PassiveRecordedFileLabels
    let palette: RecordedFileJournalPalette
    let stillCurrent: @MainActor () -> Bool
    @State private var requested: UUID?
    @State private var revision: PassiveRecordedFileRevision?
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Button {
                    guard requested == nil, stillCurrent() else { return }
                    revision = nil
                    unavailable = false
                    requested = UUID()
                } label: {
                    Text(verbatim: labels.compare)
                        .interfaceFont(size: 10, weight: .semibold)
                }
                .disabled(requested != nil)
                .controlSize(.small)
                .accessibilityIdentifier("recordedFileJournal.compareLocalHead")
                if requested != nil { ProgressView().controlSize(.small) }
            }
            if let revision {
                comparison(revision)
            } else if unavailable {
                Text(verbatim: labels.unavailable).foregroundColor(palette.textMuted)
            }
        }
        .interfaceFont(size: 10)
        .task(id: requested) {
            guard let ticket = requested, stillCurrent(), !Task.isCancelled else { return }
            let result = await PassiveRecordedFileRevision.compare(journal)
            guard !Task.isCancelled, requested == ticket, stillCurrent() else { return }
            revision = result
            unavailable = result == nil
            requested = nil
        }
        .onDisappear {
            requested = nil
            revision = nil
            unavailable = false
        }
    }

    /// - Input: the authorized journal's observed commit.
    /// - Output: only paths with proven transitions, or an explicit absence.
    /// - What: limit the footprint in the routing popover while preserving copyable evidence.
    /// - Dependencies: SwiftUI and localized labels.
    @ViewBuilder
    private func comparison(_ revision: PassiveRecordedFileRevision) -> some View {
        if revision.paths.isEmpty {
            Text(verbatim: labels.empty).foregroundColor(palette.textMuted)
        } else {
            Text(verbatim: labels.matched).foregroundColor(palette.textSecondary)
            Text(verbatim: revision.commit + " · " + revision.committedUTC)
                .foregroundColor(palette.textPrimary)
                .textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(revision.paths.indices, id: \.self) { index in
                        Text(verbatim: revision.paths[index])
                            .foregroundColor(palette.textPrimary)
                            .textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 58)
            Text(verbatim: labels.limits).foregroundColor(palette.textMuted)
        }
    }
}
