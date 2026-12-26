import AppKit
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// The only explicit operation of a budget-omitted saved row is recovering
/// its visible text. This has no ordinary MessageRow action authority.
@MainActor
package struct PassiveVisualHistoryRowControls {
    package let pending: PassiveVisualHistoryRowReceipt?
    package let failed: PassiveVisualHistoryRowReceipt?
    package let isEnabled: Bool
    package let read: @MainActor (PassiveVisualHistoryRowReceipt) -> Void

    package init(pending: PassiveVisualHistoryRowReceipt?, failed: PassiveVisualHistoryRowReceipt?,
                 isEnabled: Bool, read: @escaping @MainActor (PassiveVisualHistoryRowReceipt) -> Void) {
        self.pending = pending
        self.failed = failed
        self.isEnabled = isEnabled
        self.read = read
    }
}

/// Only the selected bounded page is mounted. Page navigation is explicit
/// and remounts this local scroll view; the ordinary chat's native scroll
/// bridge, one-pixel tail guard and row actions are never installed here.
@MainActor
package struct PassiveVisualHistoryPageSurface: View {
    package let rows: [PassiveVisualHistoryRow]
    package let scope: PassiveVisualHistoryScope
    package let language: AppLanguage
    package let rowControls: PassiveVisualHistoryRowControls?

    package init(rows: [PassiveVisualHistoryRow], scope: PassiveVisualHistoryScope, language: AppLanguage,
                 rowControls: PassiveVisualHistoryRowControls? = nil) {
        self.rows = rows
        self.scope = scope
        self.language = language
        self.rowControls = rowControls
    }

    package var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                PassiveVisualHistoryRows.make(rows: rows, scope: scope, language: language,
                                              rowControls: rowControls)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
        }
    }
}

/// Row-only saved-history presentation for a caller's own existing stack.
/// It installs neither a ScrollView nor the ordinary native row/action bridge.
@MainActor
package enum PassiveVisualHistoryRows {
    /// - Input: verified passive rows and exact source scope.
    /// - Output: the same row loop and native identity markers as the saved-history page.
    /// - What: no new scroll container, active Message or ordinary action registration.
    /// - Dependencies: passive row view and its exact native marker.
    package static func make(rows: [PassiveVisualHistoryRow], scope: PassiveVisualHistoryScope,
                             language: AppLanguage, rowControls: PassiveVisualHistoryRowControls? = nil) -> some View {
        ForEach(rows, id: \.index) { row in
            PassiveVisualHistoryPreviewRow(row: row, language: language, controls: rowControls)
                .background {
                    PassiveVisualHistoryRowMarker(identity: .init(scope: scope, index: row.index,
                                                                  messageID: Data(row.messageID.utf8)))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
    }
}

/// A saved row is deliberately not a synthesized Message or MessageRow.
/// Plain selectable text gives access to stored prose without exposing tool
/// controls, approval buttons, image loading, or invented active actions.
@MainActor
private struct PassiveVisualHistoryPreviewRow: View {
    let row: PassiveVisualHistoryRow
    let language: AppLanguage
    let controls: PassiveVisualHistoryRowControls?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(roleLabel)
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(row.timestamp, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(row.visibleTexts.enumerated()), id: \.offset) { _, text in
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if row.needsMaterialization {
                Text(label(.detailsOmitted))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if row.visibleTexts.isEmpty {
                Text(label(.noText))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if row.canReadVisibleTextIndividually, let controls {
                visibleTextControl(controls)
            }
            if let status {
                Text(label(status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("passiveSavedHistoryRow-\(row.index)")
    }

    /// - Input: controls bound to the current page and this exact row receipt.
    /// - Output: an explicit bounded text-read button and row-local status.
    /// - What: never registers an ordinary message action or opens hidden parts.
    /// - Dependencies: source eligibility flag and page-local control state.
    private func visibleTextControl(_ controls: PassiveVisualHistoryRowControls) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(label(.showSavedText)) { controls.read(row.receipt) }
                    .disabled(!controls.isEnabled)
                    .accessibilityIdentifier("showPassiveSavedText-\(row.index)")
                if controls.pending == row.receipt {
                    ProgressView().controlSize(.small)
                }
            }
            if controls.failed == row.receipt {
                Text(label(.savedTextUnavailable))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var roleLabel: String {
        switch row.role {
        case .user: return label(.userMessage)
        case .assistant: return label(.assistantMessage)
        case .system: return label(.systemMessage)
        }
    }

    private var status: PassiveVisualHistoryLabels.Key? {
        if row.persistedWasInterrupted == true { return .savedInterrupted }
        if row.persistedIsStreaming { return .savedStreaming }
        return row.persistedIsFinished ? nil : .savedUnfinished
    }

    /// - Input: one preview label.
    /// - Output: text in the explicit scene language.
    /// - What: no global localization lookup or profile access.
    /// - Dependencies: PassiveVisualHistoryLabels.
    private func label(_ key: PassiveVisualHistoryLabels.Key) -> String {
        PassiveVisualHistoryLabels.text(key, language: language)
    }
}

/// Exact stable identity of one actually mounted visual row, independent of
/// canonical string equality or a synthesized active message.
package struct PassiveVisualHistoryMountedRowIdentity: Equatable, Sendable {
    package let scope: PassiveVisualHistoryScope
    package let index: Int
    package let messageID: Data
}

/// A noninteractive native row marker. It carries only identity, not payload
/// or any scroll/action authority; its view extent is the actual mounted row.
@MainActor
package final class NativePassiveVisualHistoryRowMarkerView: NSView {
    package fileprivate(set) var identity: PassiveVisualHistoryMountedRowIdentity?

    /// - Input: point supplied by the native hit test.
    /// - Output: nil, every time.
    /// - What: never intercepts the preview's selection or scroll interaction.
    /// - Dependencies: NSView.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private struct PassiveVisualHistoryRowMarker: NSViewRepresentable {
    let identity: PassiveVisualHistoryMountedRowIdentity

    /// - Input: actual lazy SwiftUI row creation.
    /// - Output: passive mounted native identity marker.
    /// - What: no payload, no action registration, and no new layout.
    /// - Dependencies: NativePassiveVisualHistoryRowMarkerView.
    func makeNSView(context: Context) -> NativePassiveVisualHistoryRowMarkerView {
        let view = NativePassiveVisualHistoryRowMarkerView()
        view.identity = identity
        return view
    }

    /// - Input: the current lazy row and native marker.
    /// - Output: replacement exact row identity.
    /// - What: no stale identity survives reuse.
    /// - Dependencies: immutable row identity.
    func updateNSView(_ view: NativePassiveVisualHistoryRowMarkerView, context: Context) {
        view.identity = identity
    }

    /// - Input: marker removed by SwiftUI.
    /// - Output: no retained row identity.
    /// - What: does not modify other rows or the visual page.
    /// - Dependencies: NativePassiveVisualHistoryRowMarkerView.
    static func dismantleNSView(_ view: NativePassiveVisualHistoryRowMarkerView, coordinator: ()) {
        view.identity = nil
    }

    /// - Input: actual background proposal.
    /// - Output: same positive extent without additional layout.
    /// - What: marker follows the row's native geometry.
    /// - Dependencies: ProposedViewSize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativePassiveVisualHistoryRowMarkerView,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}
