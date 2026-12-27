import Foundation
import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Exact local draft ownership; edits invalidate old button receipts.
package struct StoredMemorySearchDraft {
    package private(set) var text = ""
    package private(set) var visit = UUID()

    package init() {}

    package var query: PassiveStoredMemorySearchQuery? { .init(literal: text) }

    /// - Input: exact user text directly from the displayed search field.
    /// - Output: whether this is a new draft visit.
    /// - What: byte changes including A→B→A remove old control authority.
    /// - Dependencies: String.UTF8View and UUID.
    @discardableResult
    package mutating func setText(_ value: String) -> Bool {
        guard !text.utf8.elementsEqual(value.utf8) else { return false }
        text = value
        visit = UUID()
        return true
    }

    /// - Input: no longer current scene or chat selection.
    /// - Output: new empty draft and visit.
    /// - What: an old retained UI cannot search with the successor's identity.
    /// - Dependencies: UUID.
    package mutating func invalidate() {
        text = ""
        visit = UUID()
    }

    /// - Input: exact query and the displayed draft visit.
    /// - Output: current explicit search admission before storage read.
    /// - What: never accepts stale or invalid text.
    /// - Dependencies: validated literal and current byte-exact draft.
    package func accepts(_ query: PassiveStoredMemorySearchQuery, presentedVisit: UUID) -> Bool {
        visit == presentedVisit && self.query == query
    }
}

/// Actual passive local search field and explicit Button. No autonomous search.
package struct StoredMemorySearchControls<Style: PrimitiveButtonStyle>: View {
    package let draft: StoredMemorySearchDraft
    package let canSearch: Bool
    package let language: AppLanguage
    private let style: Style
    private let onEdit: (String) -> Void
    private let onSearch: (PassiveStoredMemorySearchQuery, UUID) -> Void
    private let captureDraft: (@MainActor (UUID, Binding<String>) -> Void)?
    private let captureDraftRefreshID: UUID?

    package init(draft: StoredMemorySearchDraft, canSearch: Bool, language: AppLanguage, style: Style,
                 onEdit: @escaping (String) -> Void,
                 onSearch: @escaping (PassiveStoredMemorySearchQuery, UUID) -> Void,
                 captureDraft: (@MainActor (UUID, Binding<String>) -> Void)? = nil,
                 captureDraftRefreshID: UUID? = nil) {
        self.draft = draft
        self.canSearch = canSearch
        self.language = language
        self.style = style
        self.onEdit = onEdit
        self.onSearch = onSearch
        self.captureDraft = captureDraft
        self.captureDraftRefreshID = captureDraftRefreshID
    }

    /// - Input: fixed field label and the actual owner-bound draft binding.
    /// - Output: standard styled field or explicit test field/capture.
    /// - What: the fixture captures the real binding without global theme lookup.
    /// - Dependencies: current draft and SwiftUI TextField.
    @ViewBuilder
    private func searchField(_ placeholder: String) -> some View {
        let binding = Binding(get: { draft.text }, set: onEdit)
        if let captureDraft {
            TextField(placeholder, text: binding)
                .textFieldStyle(.plain)
                .interfaceFont(size: 10)
                .onAppear { captureDraft(draft.visit, binding) }
                .onChange(of: draft.visit) { _, visit in captureDraft(visit, binding) }
                .onChange(of: captureDraftRefreshID) { _, _ in captureDraft(draft.visit, binding) }
        } else {
            TextField(placeholder, text: binding)
                .zcodeTextFieldStyle()
                .interfaceFont(size: 10)
        }
    }

    package var body: some View {
        let labels = StoredMemorySearchLabels.localized(language)
        VStack(alignment: .leading, spacing: 4) {
            searchField(labels.placeholder)
            Button(action: {
                if let query = draft.query, canSearch { onSearch(query, draft.visit) }
            }) {
                Text(verbatim: labels.action)
                    .interfaceFont(size: 10, weight: .semibold)
            }
            .buttonStyle(style)
            .controlSize(.small)
            .disabled(!canSearch || draft.query == nil)
            .id(draft.visit)
        }
    }
}
