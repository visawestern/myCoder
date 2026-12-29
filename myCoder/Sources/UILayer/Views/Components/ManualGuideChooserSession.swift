import Foundation
import Observation
import MyCoderCore
import MyCoderStorage

/// A local chooser visit with a real owner and exact visible-preview receipts.
/// It provides selectable text only; it never writes a composer or dispatches.
@MainActor @Observable
final class ManualGuideChooserSession: Identifiable {
    nonisolated let id = UUID()
    let chatTitle: String
    let language: AppLanguage
    let browser: SkillCatalogIndexBrowser
    private let owner: ComposerCommandPresentationOwner
    private let receipt: ManualGuideChatPreviewReceipt
    private let database: DatabaseManager
    private var closed = false
    private var operation = UUID()
    private var prepared: (previewID: UUID, text: String)?
    private(set) var unavailable = false
    private(set) var preparing = false
    @ObservationIgnored private var task: Task<Void, Never>?

    /// - Input: an exact current composer owner and its independently verified storage visit.
    /// - Output: a read-only visible-shelf chooser, not an edit or send capability.
    /// - What: verifies complete project/standalone scope and matching prepared generation.
    /// - Dependencies: command presentation authority and exact saved chat receipt.
    init?(owner: ComposerCommandPresentationOwner, receipt: ManualGuideChatPreviewReceipt,
          database: DatabaseManager, chatTitle: String, language: AppLanguage) {
        guard let scope = ManualGuideChatPreviewScope(sessionID: owner.scope.chatID,
            projectID: owner.scope.projectID, projectRoot: owner.scope.projectPath,
            sessionDirectory: owner.scope.chatDirectory), scope == receipt.scope, owner.storage == receipt.storage else { return nil }
        self.owner = owner
        self.receipt = receipt
        self.database = database
        self.chatTitle = chatTitle
        self.language = language
        browser = SkillCatalogIndexBrowser(database: database, manualChooser: true)
    }

    var preparedText: String? {
        guard !closed, let prepared, browser.manualPreview?.id == prepared.previewID else { return nil }
        return prepared.text
    }

    /// - Input: the currently mounted exact composer receipt.
    /// - Output: false after close, detach, or any changed owner or visit.
    /// - What: protects even old search and metadata-control callbacks.
    /// - Dependencies: immutable chooser owner and closure state.
    func allowsInteraction(currentOwner: ComposerCommandPresentationOwner?) -> Bool {
        !closed && currentOwner == owner
    }

    /// - Input: current exact composer receipt at explicit prepared-text presentation.
    /// - Output: text only for this still-owned unchanged preview.
    /// - What: stale prepared results never render under another chat or scene.
    /// - Dependencies: exact owner and preview identity.
    func displayedPreparedText(currentOwner: ComposerCommandPresentationOwner?) -> String? {
        guard allowsInteraction(currentOwner: currentOwner) else { return nil }
        return preparedText
    }

    /// - Input: user activation of one real currently displayed edition, with live owner callback.
    /// - Output: one literal block from an unchanged owner/shelf snapshot, or unavailable.
    /// - What: revalidate before/after the detached read and never mutate draft/input or clipboard.
    /// - Dependencies: exact preview UUID, saved-chat witness and immutable catalog admission.
    func prepare(_ preview: ManualGuideBrowserPreview,
                 currentOwner: @escaping @MainActor () -> ComposerCommandPresentationOwner?) {
        guard !preparing, allowsInteraction(currentOwner: currentOwner()), browser.manualPreview == preview else { return }
        revokePreparation()
        preparing = true
        let operation = self.operation, database = self.database, receipt = self.receipt
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> VersionedSkillManualDraftReference? in
                do {
                    guard !Task.isCancelled, try database.isManualGuideChatPreviewCurrent(receipt),
                          let reference = try database.prepareVersionedSkillManualDraftReference(preview.body, page: preview.page),
                          try database.isVersionedSkillManualDraftReferenceCurrent(reference),
                          try database.isManualGuideChatPreviewCurrent(receipt) else { return nil }
                    return reference
                } catch { return nil }
            }
            let reference = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, !self.closed, self.operation == operation else { return }
            self.preparing = false
            self.task = nil
            guard currentOwner() == self.owner, self.browser.manualPreview == preview else { return }
            // Recheck on the presentation actor immediately before exposing
            // selectable text; the detached completion may have waited here.
            guard let reference, self.stillCurrent(reference),
                  let text = ManualGuideDraftAdmission.literalReferenceBlock(reference) else {
                self.unavailable = true
                return
            }
            self.prepared = (preview.id, text)
        }
    }

    /// - Input: the detached read's exact literal reference receipt.
    /// - Output: true only while both reference and chat receipts are still current.
    /// - What: bounded explicit display-time check; read failures deny presentation.
    /// - Dependencies: same database and unchanged chooser receipt.
    private func stillCurrent(_ reference: VersionedSkillManualDraftReference) -> Bool {
        do {
            guard try database.isVersionedSkillManualDraftReferenceCurrent(reference) else { return false }
            return try database.isManualGuideChatPreviewCurrent(receipt)
        } catch { return false }
    }

    /// - Input: search, page, edition, or preview visit changing.
    /// - Output: no retained prepared text or late result for that old preview.
    /// - What: invalidates only this chooser's read-only operation.
    /// - Dependencies: operation nonce and cancellation.
    func revokePreparation() {
        operation = UUID()
        task?.cancel()
        task = nil
        preparing = false
        unavailable = false
        prepared = nil
    }

    /// - Input: closing or revoking this chooser.
    /// - Output: no browser or pending presentation receipts remain.
    /// - What: prevents an old sheet callback from preparing a new chat's reference.
    /// - Dependencies: browser and operation lifetimes.
    func close() {
        closed = true
        revokePreparation()
        browser.close()
    }
}
