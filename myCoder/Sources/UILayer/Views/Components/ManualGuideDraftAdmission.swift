import Foundation
import MyCoderCore
import MyCoderStorage

/// A bounded, in-memory snapshot of unsent text and attachment identities.
/// No attachment payload is copied or read from storage.
struct ManualGuideDraftContents {
    let text: String
    private let files: [FileInfo]
    private let images: [UUID]

    /// - Input: the same mounted composer's existing draft, not history or a queued send.
    /// - Output: one bounded comparison value; attachment identities stay local.
    /// - What: retains immutable image IDs and exact file identities/paths, not file contents.
    /// - Dependencies: the ordinary attachment store's value types.
    init?(text: String, files: [FileInfo], images: [ClipboardImage]) {
        guard text.utf8.count <= 131_072, files.count <= 256, images.count <= 256,
              files.allSatisfy({ $0.name.utf8.count <= 1_024 && ($0.path?.utf8.count ?? 0) <= 16_384 })
        else { return nil }
        self.text = text
        self.files = files
        self.images = images.map(\.id)
    }

    /// - Input: currently displayed draft from the same view.
    /// - Output: exact text and attachment identity match, never inferred equality.
    /// - What: rejects changes in file path/order/identity and image replacement.
    /// - Dependencies: byte exact UTF-8 and immutable UUIDs.
    func matches(_ other: Self) -> Bool {
        text.utf8.elementsEqual(other.text.utf8) && images == other.images
            && files.count == other.files.count && zip(files, other.files).allSatisfy { a, b in
                a.id == b.id && a.type == b.type && a.name.utf8.elementsEqual(b.name.utf8)
                    && WorkspaceSceneSelectionScope.sameBytes(a.path, b.path)
            }
    }
}

/// Captured editor identity and exact local unsent contents for one opened chooser.
struct ManualGuideDraftTarget {
    let sessionID: String
    let revision: UUID
    let contents: ManualGuideDraftContents

    init?(sessionID: String, revision: UUID, contents: ManualGuideDraftContents) {
        // An ordinary literal draft is never an existing slash-command input.
        guard !sessionID.isEmpty, !contents.text.hasPrefix("/") else { return nil }
        self.sessionID = sessionID
        self.revision = revision
        self.contents = contents
    }

    /// - Input: the current exact draft target.
    /// - Output: true only for the same session, editor epoch and content.
    /// - What: reject a stale or foreign explicit Add destination.
    /// - Dependencies: byte-exact session and draft content comparison.
    func matches(_ other: Self) -> Bool {
        sessionID.utf8.elementsEqual(other.sessionID.utf8)
            && revision == other.revision && contents.matches(other.contents)
    }
}

/// A one-shot proposal only. No live UI attachment, persistence, clipboard,
/// provider, model context, execution or send route is exposed here.
@MainActor
final class ManualGuideDraftAdmission {
    private let owner: ComposerCommandPresentationOwner
    private let chooserVisit: UUID
    private let previewVisit: UUID
    private let reference: VersionedSkillManualDraftReference
    private let draftRevision: UUID
    private let originalDraft: ManualGuideDraftContents
    private let sessionID: String
    private var consumed = false

    /// - Input: an existing exact primary composer owner and current editable draft.
    /// - Output: optional proposal receipt for a separately opened local chooser.
    /// - What: requires saved exact chat and writable, ordinary (not queued) draft.
    /// - Dependencies: existing R07 presentation owner, local view/draft nonce.
    init?(owner: ComposerCommandPresentationOwner, chooserVisit: UUID, previewVisit: UUID,
          reference: VersionedSkillManualDraftReference, draftRevision: UUID,
          sessionID: String, draft: ManualGuideDraftContents, editable: Bool) {
        let scope = owner.scope
        let explicitStandalone = scope.projectID == nil && scope.projectPath == nil
            && scope.chatDirectory?.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8) == true
        guard editable, owner.localVisitID == nil, !sessionID.isEmpty,
              scope.isCompleteLocalSelection || explicitStandalone,
              scope.chatID?.utf8.elementsEqual(sessionID.utf8) == true,
              owner.storage.generation == reference.generation else { return nil }
        self.owner = owner
        self.chooserVisit = chooserVisit
        self.previewVisit = previewVisit
        self.reference = reference
        self.draftRevision = draftRevision
        originalDraft = draft
        self.sessionID = sessionID
    }

    /// - Input: a real revalidated reference selection, current exact owner and current draft.
    /// - Output: replacement text only; callers receive no write or dispatch capability.
    /// - What: denies consumed, stale, changed or hidden selection; original draft bytes stay a prefix.
    /// - Dependencies: existing owner stamp, exact shelf/catalog receipt and read-only database checks.
    func proposedText(database: DatabaseManager,
        currentOwner: ComposerCommandPresentationOwner?, chooserVisit: UUID, previewVisit: UUID,
        draftRevision: UUID, sessionID: String, currentDraft: ManualGuideDraftContents, editable: Bool) throws -> String? {
        guard !consumed, editable, owner == currentOwner, self.chooserVisit == chooserVisit,
              self.previewVisit == previewVisit, self.draftRevision == draftRevision,
              self.sessionID.utf8.elementsEqual(sessionID.utf8),
              originalDraft.matches(currentDraft), reference.generation == owner.storage.generation,
              database.localCommandStorageStamp(expectedGeneration: reference.generation) == owner.storage,
              let block = Self.literalReferenceBlock(reference),
              try database.isVersionedSkillManualDraftReferenceCurrent(reference),
              database.localCommandStorageStamp(expectedGeneration: reference.generation) == owner.storage else { return nil }
        let replacement = currentDraft.text + (currentDraft.text.isEmpty ? "" : "\n\n") + block
        guard replacement.utf8.count <= 131_072 else { return nil }
        consumed = true
        return replacement
    }

    /// - Input: the exact reviewed text and recorded metadata only.
    /// - Output: one bounded literal draft block preserving body and source, or nil.
    /// - What: formats readable provenance, never interprets or activates any text.
    /// - Dependencies: validated reference receipt and explicit byte ceiling.
    static func literalReferenceBlock(_ reference: VersionedSkillManualDraftReference) -> String? {
        let edition = reference.edition
        guard let license = edition.licenseID else { return nil }
        var lines = [
            "Local reference (literal text)",
            "Guide: " + edition.name,
            "Guide ID: " + edition.guideID,
            "Version: " + edition.versionLabel,
            "Source: " + edition.sourceOrigin + " / " + edition.sourceLocator,
            "Source revision: " + edition.sourceRevision,
            "Body SHA-256: " + reference.bodySHA256,
            "Declared license: " + license
        ]
        if let author = edition.authorDeclared { lines.append("Declared author: " + author) }
        lines += ["License notice:", reference.licenseNotice, "Reference text:", reference.markdown]
        let text = lines.joined(separator: "\n")
        return text.utf8.count <= 65_536 ? text : nil
    }
}
