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

/// Stable preview-only key; neither its row index nor Unicode spelling can
/// alias the normal MessageRow's String identity or another saved page.
package struct PassiveInlinePreviewRowKey: Hashable, Sendable {
    package let pageID: UUID
    package let index: Int
    package let messageID: Data
}

package enum PassiveInlineHistoryAnchorTarget: Sendable {
    case canonical(String)
    case preview(PassiveInlinePreviewRowKey)
}

/// The latest-ten logical interval and its actually transferred contiguous
/// preview prefix. A revoked source is never readable; the private geometry
/// rows exist only to keep the already-mounted layout inert, not as actions.
@MainActor
package struct PassiveInlineHistoryPresentation {
    struct Entry {
        let key: PassiveInlinePreviewRowKey
        let row: PassiveVisualHistoryRow

        var nativeID: String { "\(key.pageID.uuidString):\(key.index)" }
    }

    package let id: UUID
    package let scope: PassiveVisualHistoryScope
    package let nativeStamp: PassiveLazyPrependStamp
    package let previewStamp: PassiveLazyPrependStamp
    package let logicalRowCount: Int
    package let unreadPrefixCount: Int
    package let contentAuthorized: Bool
    let entries: [Entry]

    package var rows: [PassiveVisualHistoryRow] { contentAuthorized ? entries.map(\.row) : [] }
    package var geometryRowCount: Int { entries.count }
    package var hasOlder: Bool { contentAuthorized && unreadPrefixCount > 0 }

    /// - Input: first one-use bounded page at its exact logical frontier.
    /// - Output: local preview presentation with a unique independent marker stamp.
    /// - What: no canonical Message row, registry or action namespace.
    /// - Dependencies: original immutable page and initial interval.
    package static func initial(_ page: PassiveInlineHistoryState.StagedPage) -> Self {
        let stamp = page.nativeStamp
        let preview = PassiveLazyPrependStamp(owner: stamp.owner, projectRoot: stamp.projectRoot,
            hydrationVisitID: stamp.hydrationVisitID, sourceRevision: stamp.sourceRevision, revision: UUID())
        return .init(id: page.id, scope: page.scope, nativeStamp: stamp, previewStamp: preview,
                     logicalRowCount: page.logicalRowCount, unreadPrefixCount: page.unreadPrefixCount,
                     contentAuthorized: true, entries: makeEntries(page))
    }

    /// - Input: exact next source-issued contiguous predecessor page.
    /// - Output: extended interval presentation with every older preview key stable, or nil.
    /// - What: never duplicate, reorder, re-key or overwrite an already shown row.
    /// - Dependencies: current exact source stamp and absolute interval positions.
    package func prepending(_ page: PassiveInlineHistoryState.StagedPage) -> Self? {
        guard contentAuthorized, page.scope == scope, page.nativeStamp == nativeStamp,
              page.logicalRowCount == logicalRowCount, page.id != id,
              let next = entries.first?.key.index, let start = page.rows.first?.index,
              page.rows.count == next - start, page.unreadPrefixCount == max(0, start),
              page.rows.map(\.index) == Array(start..<next),
              Set(page.rows.map { Data($0.messageID.utf8) }).isDisjoint(with: Set(entries.map(\.key.messageID))) else { return nil }
        return .init(id: page.id, scope: scope, nativeStamp: nativeStamp, previewStamp: previewStamp,
                     logicalRowCount: logicalRowCount, unreadPrefixCount: page.unreadPrefixCount,
                     contentAuthorized: true, entries: Self.makeEntries(page) + entries)
    }

    /// - Input: actual preview registry's exact marker identity.
    /// - Output: the distinct typed SwiftUI anchor key in this authorized presentation only.
    /// - What: no canonical key conversions or lookup by equivalent Unicode spelling.
    /// - Dependencies: page-local marker and immutable row key.
    package func target(nativeID: String) -> PassiveInlinePreviewRowKey? {
        guard contentAuthorized else { return nil }
        return entries.first { $0.nativeID.utf8.elementsEqual(nativeID.utf8) }?.key
    }

    /// - Input: revoked displayed payload authority with a still-mounted reader.
    /// - Output: geometrically identical private entries, no readable rows or preview anchor.
    /// - What: preserve layout without exposing stale text, links, selection or navigation.
    /// - Dependencies: original immutable row shapes and exact presentation identity.
    package func redacted() -> Self {
        .init(id: id, scope: scope, nativeStamp: nativeStamp, previewStamp: previewStamp,
              logicalRowCount: logicalRowCount, unreadPrefixCount: unreadPrefixCount,
              contentAuthorized: false, entries: entries)
    }

    /// - Input: this bounded transferred page only. - Output: its stable namespaced keys.
    /// - What: avoid canonical String identity collisions. - Dependencies: exact UTF-8 storage row.
    private static func makeEntries(_ page: PassiveInlineHistoryState.StagedPage) -> [Entry] {
        page.rows.map { row in
            .init(key: .init(pageID: page.id, index: row.index, messageID: Data(row.messageID.utf8)), row: row)
        }
    }
}

@MainActor
extension PassiveVisualHistoryRows {
    /// - Input: this scene's inline presentation and its separate preview-native registry.
    /// - Output: one same-stack preview row loop with stable typed identities.
    /// - What: source-revoked rows are hidden, noninteractive and inaccessible geometry only.
    /// - Dependencies: exact preview stamp and existing passive row surface; no canonical markers.
    @ViewBuilder
    package static func makeInline(_ page: PassiveInlineHistoryPresentation?, language: AppLanguage,
                                   registry: PassiveLazyRowRegistry) -> some View {
        if let page {
            ForEach(page.entries, id: \.key) { entry in
                PassiveVisualHistoryPreviewRow(row: entry.row, language: language, controls: nil,
                                               allowsTextSelection: page.contentAuthorized)
                    .opacity(page.contentAuthorized ? 1 : 0)
                    .allowsHitTesting(page.contentAuthorized)
                    .accessibilityHidden(!page.contentAuthorized)
                    .id(entry.key)
                    .background {
                        // Geometry identity has no navigation/interaction authority.
                        // Keep the same actual layout subtree when text is revoked.
                        PassiveVisualHistoryRowMarker(identity: .init(scope: page.scope, index: entry.key.index,
                                                                      messageID: entry.key.messageID))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .background {
                        if page.contentAuthorized {
                            PassiveLazyRowMarker(registry: registry, stamp: page.previewStamp, rowID: entry.nativeID)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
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
    let allowsTextSelection: Bool

    init(row: PassiveVisualHistoryRow, language: AppLanguage, controls: PassiveVisualHistoryRowControls?,
         allowsTextSelection: Bool = true) {
        self.row = row
        self.language = language
        self.controls = controls
        self.allowsTextSelection = allowsTextSelection
    }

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
                displayText(text)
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

    /// - Input: one saved row's text.
    /// - Output: same measured text with selection only for an authorized visible row.
    /// - What: geometry-only stale shell cannot retain an interactive text-selection subtree.
    /// - Dependencies: explicit presentation authorization.
    @ViewBuilder
    private func displayText(_ text: String) -> some View {
        if allowsTextSelection {
            Text(verbatim: text).textSelection(.enabled)
        } else {
            Text(verbatim: text).textSelection(.disabled)
        }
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
