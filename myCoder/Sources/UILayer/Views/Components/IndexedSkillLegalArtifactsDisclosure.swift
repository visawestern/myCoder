import Foundation
import SwiftUI
import UniformTypeIdentifiers
import MyCoderCore
import MyCoderStorage

/// Exact receipt and visit gate shared by the real disclosure and tests.
/// A later same-edition visit never accepts an earlier asynchronous result.
struct IndexedSkillLegalDisclosureState {
    private(set) var selected: VersionedSkillEditionBody?
    private(set) var visit: UUID?
    private(set) var receipts: [VersionedReviewedLegalArtifacts.Receipt] = []
    private(set) var loading = false
    private(set) var unavailable = false

    /// - Input: one explicitly selected DB receipt.
    /// - Output: a unique visit for the pending passive read.
    /// - What: replaces any prior disclosure, including an earlier A→B→A visit.
    /// - Dependencies: exact receipt identity and UUID.
    mutating func begin(_ body: VersionedSkillEditionBody) -> UUID {
        let token = UUID()
        selected = body
        visit = token
        receipts = []
        loading = true
        unavailable = false
        return token
    }

    /// - Input: exact captured receipt, visit and optional completed result.
    /// - Output: whether this live visit still accepts the result.
    /// - What: reject results for old generation, source, body or expired visit.
    /// - Dependencies: exact selected receipt and visit.
    @discardableResult
    mutating func complete(_ result: [VersionedReviewedLegalArtifacts.Receipt]?,
                           body: VersionedSkillEditionBody, visit token: UUID) -> Bool {
        guard visit == token, selected == body, loading else { return false }
        receipts = result ?? []
        unavailable = receipts.isEmpty
        loading = false
        return true
    }

    /// - Input: close, replacement or unmount of the current edition.
    /// - Output: a fully empty legal display with no live visit.
    /// - What: old asynchronous completions cannot recreate this disclosure.
    /// - Dependencies: none.
    mutating func reset() {
        selected = nil
        visit = nil
        receipts = []
        loading = false
        unavailable = false
    }
}

/// Explicit offline legal-text disclosure in the existing passive edition view.
/// No resource is read until a user opens it. No active skill is installed,
/// configured, executed or sent to a model. The default closed state is empty.
@MainActor
struct IndexedSkillLegalArtifactsDisclosure: View {
    let bodyReceipt: VersionedSkillEditionBody
    let language: AppLanguage
    let palette: SkillCatalogReferencePalette

    @State private var state = IndexedSkillLegalDisclosureState()
    @State private var task: Task<Void, Never>?

    private var labels: SkillCatalogLegalLabels { .localized(language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                toggle()
            } label: {
                Text(verbatim: state.selected == bodyReceipt ? labels.close : labels.read)
            }
            if state.selected == bodyReceipt {
                if state.loading {
                    ProgressView().controlSize(.small)
                } else if state.unavailable {
                    Text(verbatim: labels.unavailable).foregroundColor(palette.textMuted)
                } else {
                    ForEach(state.receipts) { receipt in
                        IndexedSkillLegalArtifactContent(receipt: receipt, language: language, palette: palette)
                    }
                }
            }
        }
        .onChange(of: bodyReceipt) { _, _ in clear() }
        .onDisappear { clear() }
    }

    /// - Input: current explicitly selected edition.
    /// - Output: starts one bounded background legal read, or closes this visit.
    /// - What: decoding never occupies MainActor; stale visit completions are
    ///   rejected and cancellation never starts external work.
    /// - Dependencies: exact receipt identity and fixed local bundle read.
    private func toggle() {
        if state.selected == bodyReceipt {
            clear()
            return
        }
        clear()
        let captured = bodyReceipt
        let token = state.begin(captured)
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try VersionedReviewedReferencePack.bundledLegalArtifacts(for: captured)
        }
        task = Task {
            do {
                let receipts = try await withTaskCancellationHandler(operation: {
                    try await worker.value
                }, onCancel: {
                    worker.cancel()
                })
                guard !Task.isCancelled else { return }
                state.complete(receipts, body: captured, visit: token)
            } catch {
                guard !Task.isCancelled else { return }
                state.complete(nil, body: captured, visit: token)
            }
        }
    }

    /// - Input: explicit close, changed receipt, or view disappearance.
    /// - Output: no active legal visit or retained artifact bodies.
    /// - What: cancels the passive task and prevents stale A→B→A delivery.
    /// - Dependencies: view-owned task and disclosure state.
    private func clear() {
        task?.cancel()
        task = nil
        state.reset()
    }
}

/// Literal display/export of one already verified full public legal artifact.
/// The export is an explicit user action through the system save panel.
@MainActor
struct IndexedSkillLegalArtifactContent: View {
    let receipt: VersionedReviewedLegalArtifacts.Receipt
    let language: AppLanguage
    let palette: SkillCatalogReferencePalette
    @State private var exporting = false
    @State private var exportError = false

    private var labels: SkillCatalogLegalLabels { .localized(language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: receipt.descriptor.licenseID + " · " + receipt.descriptor.kind.rawValue)
                .fontWeight(.medium)
            Text(verbatim: receipt.descriptor.sourceRepo + " · " + receipt.descriptor.sourcePath)
            Text(verbatim: "SHA-256: " + receipt.descriptor.sha256)
                .textSelection(.enabled)
            ScrollView {
                Text(verbatim: receipt.text)
                    .interfaceFont(size: 11, design: .monospaced)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 80, maxHeight: 260)
            Button {
                exportError = false
                exporting = true
            } label: {
                Text(verbatim: labels.export)
            }
            if exportError {
                Text(verbatim: labels.exportUnavailable)
            }
        }
        .interfaceFont(size: 11)
        .foregroundColor(palette.textSecondary)
        .fileExporter(isPresented: $exporting, document: ReviewedLegalTextDocument(bytes: receipt.utf8),
                      contentType: .plainText, defaultFilename: receipt.id + ".txt") { result in
            if case .failure = result { exportError = true }
        }
    }
}

/// No path is derived from guide text; the user's system save panel chooses
/// the destination and receives the original verified UTF-8 data.
struct ReviewedLegalTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let bytes: Data

    /// - Input: already verified complete artifact bytes.
    /// - Output: a plain-text export document.
    /// - What: retains exact bytes without re-encoding or truncation.
    /// - Dependencies: Foundation Data.
    init(bytes: Data) {
        self.bytes = bytes
    }

    /// - Input: a system read configuration.
    /// - Output: refusal; this is an export-only document.
    /// - What: never accepts or opens an arbitrary external file.
    /// - Dependencies: FileDocument protocol.
    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    /// - Input: system write configuration after explicit user export.
    /// - Output: an exact regular-file byte wrapper for the save panel.
    /// - What: preserve complete legal text bytes, including line endings.
    /// - Dependencies: Foundation FileWrapper and verified Data.
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        exactFileWrapper()
    }

    /// - Input: the immutable verified artifact's original bytes.
    /// - Output: its exact ordinary file wrapper, reused by the export callback.
    /// - What: does not write anything or choose a destination.
    /// - Dependencies: Foundation FileWrapper.
    func exactFileWrapper() -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}
