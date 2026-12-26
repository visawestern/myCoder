import SwiftUI
import MyCoderCore
import MyCoderServices

/// Explicit saved-history surface for one mounted scene. It intentionally
/// does not replace the ordinary chat, its controls, or its scroll bridge.
@MainActor
package struct PassiveVisualHistoryBrowser: View {
    package let request: PassiveVisualHistoryRequest
    package let showsClose: Bool
    package let isCurrent: @MainActor () -> Bool
    // The current presentation can change language without changing the
    // immutable saved-read request, native ownership, or task identity.
    private let presentationLanguage: AppLanguage?
    @State private var state = PassiveVisualHistoryBrowserState()
    @Environment(\.dismiss) private var dismiss

    package init(request: PassiveVisualHistoryRequest, showsClose: Bool = true,
                 presentationLanguage: AppLanguage? = nil, isCurrent: @escaping @MainActor () -> Bool) {
        self.request = request
        self.showsClose = showsClose
        self.presentationLanguage = presentationLanguage
        self.isCurrent = isCurrent
    }

    private var language: AppLanguage { presentationLanguage ?? request.language }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            switch state.phase {
            case .loading:
                messageState(.loading, showsProgress: true)
            case .unavailable:
                // Ordinary read-only centers cannot close/reopen a sheet.
                // Retry is explicit and tied to this failed mounted read only.
                let retry = showsClose ? nil : state.retryPermit(request, isCurrent: isCurrent)
                messageState(.unavailable, retry: retry)
            case .empty:
                messageState(.empty)
            case .ready:
                if let page = state.page, let opening = state.opening {
                    let presentedPageID = state.pageID
                    PassiveVisualHistoryPageSurface(rows: state.displayRows, scope: request.scope, language: language,
                                                    rowControls: rowControls(presentedPageID: presentedPageID))
                        .id(presentedPageID)
                    pageControls(page: page, presentedPageID: presentedPageID, totalRows: opening.interval.rowCount)
                }
            }
        }
        .padding(16)
        .frame(minWidth: showsClose ? 520 : 0, minHeight: showsClose ? 360 : 0)
        .task(id: request.id) { await state.open(request, isCurrent: isCurrent) }
        .onDisappear {
            state.cancel()
            request.leave()
        }
    }

    /// - Input: identity of the page rendering this row control.
    /// - Output: controls for one exact bounded saved-text read.
    /// - What: captures the rendered visit before starting the async action.
    /// - Dependencies: page-local state and original read request.
    private func rowControls(presentedPageID: UUID) -> PassiveVisualHistoryRowControls {
        .init(pending: state.materializingReceipt, failed: state.failedMaterializationReceipt,
              isEnabled: !state.isPaging && state.materializingReceipt == nil) { receipt in
            Task {
                await state.materialize(receipt, presentedPageID: presentedPageID,
                                        request: request, isCurrent: isCurrent)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label(.title))
                    .font(.headline)
                Spacer()
                if showsClose {
                    Button(AppLocalization.string(forEnglish: "Close", language: language)) { dismiss() }
                }
            }
            Text(label(.explanation))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// - Input: a read-only browser state label, optional activity indication and exact Retry permit.
    /// - Output: a passive status placeholder, optionally the explicit unavailable-center read.
    /// - What: an unavailable or empty result never becomes a fake message or canonical control.
    /// - Dependencies: PassiveVisualHistoryLabels and the exact browser state.
    private func messageState(_ key: PassiveVisualHistoryLabels.Key, showsProgress: Bool = false,
                              retry: PassiveVisualHistoryBrowserState.RetryPermit? = nil) -> some View {
        VStack(spacing: 8) {
            if showsProgress { ProgressView() }
            Text(label(key))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let retry {
                Button(label(.retrySavedHistory)) {
                    Task { await state.retry(retry, request: request, isCurrent: isCurrent) }
                }
                .accessibilityIdentifier("retryPassiveSavedHistory")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// - Input: actual bounded page, its rendered ID and interval row count.
    /// - Output: explicit older/newer page controls and numeric range.
    /// - What: a control retains the rendered page, not the page current when its task starts.
    /// - Dependencies: page cursor availability and browser state.
    private func pageControls(page: PassiveVisualHistoryPage, presentedPageID: UUID, totalRows: Int) -> some View {
        HStack {
            Button(label(.olderPage)) {
                Task {
                    await state.navigate(older: true, presentedPageID: presentedPageID,
                                         request: request, isCurrent: isCurrent)
                }
            }
            .disabled(state.isPaging || state.materializingReceipt != nil || page.olderCursor == nil)
            Spacer()
            if state.isPaging {
                ProgressView()
                    .controlSize(.small)
            }
            if let first = page.rows.first, let last = page.rows.last {
                Text(verbatim: "\(first.index + 1)–\(last.index + 1) / \(totalRows)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(label(.newerPage)) {
                Task {
                    await state.navigate(older: false, presentedPageID: presentedPageID,
                                         request: request, isCurrent: isCurrent)
                }
            }
            .disabled(state.isPaging || state.materializingReceipt != nil || page.newerCursor == nil)
        }
    }

    /// - Input: one preview label.
    /// - Output: text in the explicit scene language.
    /// - What: no global localization lookup or profile access.
    /// - Dependencies: PassiveVisualHistoryLabels.
    private func label(_ key: PassiveVisualHistoryLabels.Key) -> String {
        PassiveVisualHistoryLabels.text(key, language: language)
    }
}
