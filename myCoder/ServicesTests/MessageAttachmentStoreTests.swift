import Testing
import Foundation
import Combine
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

private struct MockClipboardProvider: ClipboardProviding {
    let result: ClipboardPasteResult

    func consume() -> ClipboardPasteResult {
        result
    }
}

@MainActor
@Suite("Message Attachment Store")
struct MessageAttachmentStoreTests {

    @Test("Import PNG result adds image with base64")
    @MainActor
    func importPNG() {
        let store = MessageAttachmentStore()
        let result = ClipboardPasteResult(
            images: [ClipboardImage(base64: "abc123", mimeType: "image/png")]
        )
        store.importFromPasteboard(using: MockClipboardProvider(result: result))
        #expect(store.attachedImages.count == 1)
        #expect(!store.attachedImages[0].base64.isEmpty)
        #expect(store.lastImportError == nil)
    }

    @Test("Empty import sets lastImportError")
    @MainActor
    func emptyImportSetsError() {
        let store = MessageAttachmentStore()
        store.importFromPasteboard(using: MockClipboardProvider(result: ClipboardPasteResult()))
        #expect(store.attachedImages.isEmpty)
        #expect(store.lastImportError != nil)
    }

    @Test("Import dedupes files by path")
    @MainActor
    func dedupeFiles() {
        let store = MessageAttachmentStore()
        let file = FileInfo(name: "a.swift", type: .swift, path: "/tmp/a.swift")
        let result = ClipboardPasteResult(files: [file, file])
        store.importResult(result)
        #expect(store.attachedFiles.count == 1)
    }

    @Test("Clear removes attachments and error")
    @MainActor
    func clear() {
        let store = MessageAttachmentStore()
        store.importResult(ClipboardPasteResult(
            images: [ClipboardImage(base64: "x", mimeType: "image/png")],
            files: [FileInfo(name: "a.txt", type: .unknown, path: "/tmp/a.txt")]
        ))
        store.clear()
        #expect(store.attachedImages.isEmpty)
        #expect(store.attachedFiles.isEmpty)
        #expect(store.lastImportError == nil)
    }

    @Test("Restoring an empty draft on chat open publishes no unchanged attachment lists")
    @MainActor
    func emptyDraftRestoreDoesNotPublish() {
        let store = MessageAttachmentStore()
        var publications = 0
        var callbacks = 0
        let subscription = store.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel() }
        store.onChange = { callbacks += 1 }

        // The first call models composer owner reset, the second the loaded empty snapshot.
        store.restoreDraftAttachments(images: [], files: [])
        store.restoreDraftAttachments(images: [], files: [])
        #expect(store.attachedImages.isEmpty)
        #expect(store.attachedFiles.isEmpty)
        #expect(publications == 0)
        #expect(callbacks == 0)

        // Ordinary replacements must keep their documented notification contract.
        store.replaceImages([])
        store.replaceFiles([])
        #expect(publications == 2)
        #expect(callbacks == 2)
    }

    @Test("Draft restore preserves new attachment identity and clears previous chat attachments")
    @MainActor
    func draftRestorePreservesRealAttachmentChanges() {
        let store = MessageAttachmentStore()
        let image = ClipboardImage(base64: "image", mimeType: "image/png")
        let file = FileInfo(name: "draft.swift", type: .swift, path: "/tmp/draft.swift")
        let otherImage = ClipboardImage(base64: "other", mimeType: "image/jpeg")
        var publications = 0
        var callbacks = 0
        let subscription = store.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel() }
        store.onChange = { callbacks += 1 }

        // Empty-to-empty files do not publish when just images are restored.
        store.restoreDraftAttachments(images: [image], files: [])
        #expect(store.attachedImages.map(\.id) == [image.id])
        #expect(store.attachedImages.first?.base64 == image.base64)
        #expect(store.attachedFiles.isEmpty)
        #expect(publications == 1)
        #expect(callbacks == 1)

        // Nonempty replacements are still published, even if the other list is empty.
        store.restoreDraftAttachments(images: [otherImage], files: [file])
        #expect(store.attachedImages.map(\.id) == [otherImage.id])
        #expect(store.attachedImages.first?.base64 == otherImage.base64)
        #expect(store.attachedImages.first?.mimeType == otherImage.mimeType)
        #expect(store.attachedFiles.map(\.id) == [file.id])
        #expect(store.attachedFiles.first?.path == file.path)
        #expect(publications == 3)
        #expect(callbacks == 3)

        // Both previous-chat lists must be cleared before the next owner can use the editor.
        store.restoreDraftAttachments(images: [], files: [])
        #expect(store.attachedImages.isEmpty)
        #expect(store.attachedFiles.isEmpty)
        #expect(publications == 5)
        #expect(callbacks == 5)

        store.restoreDraftAttachments(images: [], files: [])
        #expect(publications == 5)
        #expect(callbacks == 5)
    }

    @Test("Import from drop result works")
    @MainActor
    func importDropResult() {
        let store = MessageAttachmentStore()
        store.importResult(ClipboardPasteResult(
            images: [ClipboardImage(base64: "drop", mimeType: "image/png")]
        ))
        #expect(store.attachedImages.count == 1)
        #expect(store.attachedImages[0].base64 == "drop")
    }
}
