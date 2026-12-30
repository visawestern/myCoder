import Foundation
import Observation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// A local chooser visit with a real owner and exact visible-preview receipts.
/// It provides selectable text and a one-shot draft proposal; never dispatches.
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
    private var prepared: (previewID: UUID, text: String, reference: VersionedSkillManualDraftReference)?
    private let draftTarget: ManualGuideDraftTarget?
    private(set) var unavailable = false
    private(set) var preparing = false
    @ObservationIgnored private var task: Task<Void, Never>?
    private(set) var taskStack = ""
    private(set) var taskMetadataStatus = SkillCatalogIndexReadStatus.idle
    private var taskMetadataOperation = UUID()
    private var taskSuggestions: [TaskGuidanceMetadataShortlist.Suggestion]?
    @ObservationIgnored private var taskMetadataRead: Task<Void, Never>?

    /// - Input: an exact current composer owner and its independently verified storage visit.
    /// - Output: a read-only visible-shelf chooser, not an edit or send capability.
    /// - What: verifies complete project/standalone scope and matching prepared generation.
    /// - Dependencies: command presentation authority and exact saved chat receipt.
    init?(owner: ComposerCommandPresentationOwner, receipt: ManualGuideChatPreviewReceipt,
          database: DatabaseManager, chatTitle: String, language: AppLanguage,
          draftTarget: ManualGuideDraftTarget? = nil) {
        guard let scope = ManualGuideChatPreviewScope(sessionID: owner.scope.chatID,
            projectID: owner.scope.projectID, projectRoot: owner.scope.projectPath,
            sessionDirectory: owner.scope.chatDirectory), scope == receipt.scope, owner.storage == receipt.storage else { return nil }
        self.owner = owner
        self.receipt = receipt
        self.database = database
        self.chatTitle = chatTitle
        self.language = language
        self.draftTarget = owner.localVisitID == nil && draftTarget.map({
            owner.scope.chatID?.utf8.elementsEqual($0.sessionID.utf8) == true
        }) == true ? draftTarget : nil
        browser = SkillCatalogIndexBrowser(database: database, manualChooser: true)
    }

    /// Only the primary saved composer can supply an editable draft target.
    var hasDraftTarget: Bool { !closed && draftTarget != nil }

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
            self.prepared = (preview.id, text, reference)
        }
    }

    /// - Input: explicit Add on the already disclosed, prepared edition and live draft/owner.
    /// - Output: true only if the host applied one exact literal replacement to its own draft.
    /// - What: no automatic insertion, no substitute edition, no provider or command action.
    /// - Dependencies: same chooser/preview, saved chat, exact one-shot draft and shelf admission.
    func appendPrepared(previewID: UUID, currentOwner: () -> ComposerCommandPresentationOwner?,
                        currentDraft: () -> ManualGuideDraftTarget?,
                        apply: (ComposerCommandPresentationOwner, ManualGuideDraftTarget, String, ManualGuideChatPreviewReceipt) -> Bool) -> Bool {
        guard !preparing, allowsInteraction(currentOwner: currentOwner()),
              let prepared, prepared.previewID == previewID, browser.manualPreview?.id == previewID,
              let draftTarget else { return false }
        guard let target = currentDraft(), draftTarget.matches(target),
              let admission = ManualGuideDraftAdmission(owner: owner, chooserVisit: id, previewVisit: previewID,
                reference: prepared.reference, draftRevision: draftTarget.revision,
                sessionID: draftTarget.sessionID, draft: draftTarget.contents, editable: true) else {
            revokePreparation()
            unavailable = true
            return false
        }
        do {
            // The external owner callback precedes the final physical receipt checks.
            guard let replacement = try admission.proposedText(database: database, currentOwner: currentOwner(),
                chooserVisit: id, previewVisit: previewID, draftRevision: target.revision, sessionID: target.sessionID,
                currentDraft: target.contents, editable: true),
                  stillCurrent(prepared.reference), browser.manualPreview?.id == previewID else {
                revokePreparation()
                unavailable = true
                return false
            }
            // Retire before the host callback so even a reentrant Add cannot
            // consume this same visible selection twice.
            revokePreparation()
            guard apply(owner, target, replacement, receipt) else {
                unavailable = true
                return false
            }
            return true
        } catch {
            revokePreparation()
            unavailable = true
            return false
        }
    }

    /// - Input: an explicit local exact stack filter change.
    /// - Output: stale manual task search results revoked.
    /// - What: no inference from draft or current project, no auto search.
    /// - Dependencies: chooser lifetime and search operation nonce.
    func editTaskStack(_ value: String) {
        guard !closed, !taskStack.utf8.elementsEqual(value.utf8) else { return }
        revokeTaskMetadata()
        taskStack = value
    }

    /// - Input: explicit manual task-search control and current owner callback.
    /// - Output: bounded visible edition metadata from the actual local SQL index.
    /// - What: use only the visible search field and explicitly declared stack, no history,
    ///   draft, guide body, install, prompt, provider or automatic selection.
    /// - Dependencies: exact chooser receipt, task metadata read and final publication gate.
    func searchTaskMetadata(currentOwner: @escaping @MainActor () -> ComposerCommandPresentationOwner?) {
        guard allowsInteraction(currentOwner: currentOwner()) else { return }
        revokeTaskMetadata()
        revokePreparation()
        let operation = taskMetadataOperation, text = browser.draft.text, stack = taskStack
        let database = self.database, receipt = self.receipt
        taskMetadataStatus = .loading
        taskMetadataRead = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> TaskGuidanceMetadataShortlist.ChooserTaskMetadata? in
                do {
                    return try TaskGuidanceMetadataShortlist.prepareChooserTask(taskText: text, declaredStack: stack,
                        receipt: receipt, database: database)
                } catch { return nil }
            }
            let prepared = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, !self.closed, self.taskMetadataOperation == operation else { return }
            self.taskMetadataRead = nil
            self.taskMetadataStatus = .idle
            guard currentOwner() == self.owner, !self.closed, self.taskMetadataOperation == operation,
                  self.browser.draft.text.utf8.elementsEqual(text.utf8),
                  self.taskStack.utf8.elementsEqual(stack.utf8) else { return }
            do {
                guard let prepared, let visible = try TaskGuidanceMetadataShortlist.chooserMetadataForPublication(
                    prepared, database: database) else {
                    self.taskMetadataStatus = .unavailable
                    return
                }
                self.taskSuggestions = visible
                self.taskMetadataStatus = .ready
            } catch { self.taskMetadataStatus = .unavailable }
        }
    }

    /// - Input: exact current visible owner of the chooser.
    /// - Output: immutable metadata observed at read time, never a body action.
    /// - What: memory-only render guard avoids repeated SQL/frame reads.
    /// - Dependencies: owner receipt, generation and operation lifetime.
    func displayedTaskMetadata(currentOwner: ComposerCommandPresentationOwner?) -> [TaskGuidanceMetadataShortlist.Suggestion]? {
        guard allowsInteraction(currentOwner: currentOwner), taskMetadataStatus == .ready,
              database.startupReadReceipt == receipt.storage.generation else { return nil }
        return taskSuggestions
    }

    /// - Input: explicit field/search/owner lifetime change.
    /// - Output: cancelled read and absent old metadata.
    /// - What: revoke only this local manual suggestion display.
    /// - Dependencies: operation nonce and task cancellation.
    func revokeTaskMetadata() {
        taskMetadataOperation = UUID()
        taskMetadataRead?.cancel()
        taskMetadataRead = nil
        taskMetadataStatus = .idle
        taskSuggestions = nil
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
        revokeTaskMetadata()
        browser.close()
    }
}
