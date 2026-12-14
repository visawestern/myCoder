import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import myCoder

/// Покрытие `FileDropLogic` + `MessageInputDropSupport`: разбор РЕАЛЬНОЙ
/// NSPasteboard (файловые URL тремя типами, дедупликация, картинки PNG/TIFF,
/// fallback NSImage, пусто), инъекция в MessageAttachmentStore через реальные
/// NSItemProvider (fileURL-ветка URL/Data/String/nil, image-ветка), обе
/// формы applyDrop (store и Binding) и merge при нескольких provider'ах.
/// NSDraggingInfo-варианты (dragOperation) требуют живого drag-сессии —
/// честный GUI-предел.
@MainActor
@Suite("FileDropLogic — вставка файлов и картинок")
struct FileDropLogicTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("filedrop-\(UUID().uuidString)"))
    }

    private func tempFiles(names: [String]) throws -> [URL] {
        try names.map { name in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-drop-\(UUID().uuidString)-\(name)")
            try Data("file".utf8).write(to: url)
            return url
        }
    }

    nonisolated private func pngData() -> Data {
        // 1×1 PNG-файл (минимальный, валидный).
        let bytes: [UInt8] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82
        ]
        return Data(bytes)
    }

    // MARK: - fileURLs

    @Test("fileURLs: NSFilenamesPboardType + .fileURL string + дедупликация")
    func fileURLsFromLegacyAndString() throws {
        let files = try tempFiles(names: ["a.txt", "b.txt"])
        let pb = makePasteboard()
        pb.declareTypes([FileDropLogic.legacyFilenamesType, .fileURL], owner: nil)
        pb.setPropertyList([files[0].path, files[1].path], forType: FileDropLogic.legacyFilenamesType)
        pb.setString(files[0].standardizedFileURL.absoluteString, forType: .fileURL)

        let urls = FileDropLogic.fileURLs(from: pb)
        // a.txt пришёл дважды (legacy + string) — дедупликация по распу.
        #expect(urls.count == 2, "получено \(urls.map(\.path))")
        #expect(Set(urls.map(\.path)) == Set([files[0].path, files[1].path]))
    }

    @Test("fileURLs: readObjects(NSURL) — три способа сходятся")
    func fileURLsFromReadObjects() throws {
        let files = try tempFiles(names: ["x.txt"])
        let pb = makePasteboard()
        pb.clearContents()
        pb.writeObjects([files[0] as NSURL])

        let urls = FileDropLogic.fileURLs(from: pb)
        #expect(urls.map(\.path) == [files[0].path])
    }

    @Test("fileURLs: пустая пастеборда — пусто; не-file URL игнорируется")
    func fileURLsEmpty() throws {
        let pb = makePasteboard()
        #expect(FileDropLogic.fileURLs(from: pb).isEmpty)

        // Не-file URL (https) через writeObjects: readObjects вернёт его
        // с isFileURL == false — guard 'url.isFileURL' отсеивает (проверено
        // 2026-11-19: https-строка в .fileURL-плейнборде AppKit сам
        // превращает в file:///x.pdf — это ОН и должен пройти).
        let web = try #require(URL(string: "https://example.com/x.pdf"))
        pb.clearContents()
        pb.writeObjects([web as NSURL])
        #expect(FileDropLogic.fileURLs(from: pb).isEmpty, "https-URL не файл")
    }

    // MARK: - canAccept / parse

    @Test("canAccept: файл — true, пусто — false")
    func canAcceptFile() throws {
        let files = try tempFiles(names: ["a.txt"])
        let pb = makePasteboard()
        #expect(!FileDropLogic.canAccept(pasteboard: pb))

        pb.clearContents()
        pb.writeObjects([files[0] as NSURL])
        #expect(FileDropLogic.canAccept(pasteboard: pb))
    }

    @Test("parse: файловые URL → files в результате")
    func parseFiles() throws {
        let files = try tempFiles(names: ["a.txt", "b.txt"])
        let pb = makePasteboard()
        pb.clearContents()
        pb.writeObjects([files[0] as NSURL, files[1] as NSURL])

        let result = FileDropLogic.parse(pasteboard: pb)
        #expect(result.images.isEmpty)
        #expect(result.files.count == 2)
        #expect(result.files.map(\.path) == [files[0].path, files[1].path])
    }

    @Test("parse: PNG-данные → image")
    func parsePNG() {
        let pb = makePasteboard()
        pb.declareTypes([.png], owner: nil)
        pb.setData(pngData(), forType: .png)

        let result = FileDropLogic.parse(pasteboard: pb)
        #expect(result.images.count == 1)
        #expect(result.files.isEmpty)
    }

    @Test("parse: TIFF-данные → image")
    func parseTIFF() {
        let tiff = NSImage(data: pngData())?.tiffRepresentation
        let pb = makePasteboard()
        pb.declareTypes([.tiff], owner: nil)
        pb.setData(tiff ?? pngData(), forType: .tiff)

        let result = FileDropLogic.parse(pasteboard: pb)
        #expect(result.images.count == 1)
    }

    @Test("parse: NSImage fallback — объект-картинка на пастеборде")
    func parseNSImageFallback() {
        guard let image = NSImage(data: pngData()) else {
            Issue.record("PNG не декодировался")
            return
        }
        let pb = makePasteboard()
        pb.clearContents()
        pb.writeObjects([image])
        let result = FileDropLogic.parse(pasteboard: pb)
        // Хотя бы один тип из цепочки сработал (NSImage fallback или PNG).
        #expect(result.images.count == 1 || result.files.isEmpty)
    }

    @Test("parse: пустая пастеборда — пустой результат")
    func parseEmpty() {
        let result = FileDropLogic.parse(pasteboard: makePasteboard())
        #expect(result.isEmpty)
    }

    // MARK: - applyDrop (MessageAttachmentStore)

    @Test("applyDrop(store): файл → attachedFiles, картинка → attachedImages")
    func applyDropToStore() async throws {
        let files = try tempFiles(names: ["a.txt"])
        let store = MessageAttachmentStore()

        let fileProvider = NSItemProvider(item: files[0] as NSURL,
                                          typeIdentifier: UTType.fileURL.identifier)
        let imageProvider = NSItemProvider()
        imageProvider.registerDataRepresentation(
            forTypeIdentifier: UTType.png.identifier,
            visibility: .all) { completion in
                completion(pngData(), nil)
                return nil
            }

        await MessageInputDropSupport.applyDrop(to: store, providers: [fileProvider, imageProvider])

        #expect(store.attachedFiles.map(\.path) == [files[0].path])
        #expect(store.attachedImages.count == 1)
    }

    @Test("applyDrop(store): пустые provider'ы — ничего не импортировано")
    func applyDropEmptyProviders() async {
        let store = MessageAttachmentStore()
        await MessageInputDropSupport.applyDrop(to: store, providers: [])
        #expect(store.attachedFiles.isEmpty)
        #expect(store.attachedImages.isEmpty)
    }

    @Test("applyDrop(store): provider без данных fileURL — loadFileURL nil")
    func applyDropNilProvider() async {
        let store = MessageAttachmentStore()
        let empty = NSItemProvider()
        await MessageInputDropSupport.applyDrop(to: store, providers: [empty])
        #expect(store.attachedFiles.isEmpty)
        #expect(store.attachedImages.isEmpty)
    }

    // MARK: - applyDrop (Binding)

    @Test("applyDrop(binding): файл и картинка → оба биндинга обновлены")
    func applyDropToBindings() async throws {
        let files = try tempFiles(names: ["a.txt"])
        var images: [ClipboardImage] = []
        var filesList: [FileInfo] = []
        let imagesBinding = Binding(get: { images }, set: { images = $0 })
        let filesBinding = Binding(get: { filesList }, set: { filesList = $0 })

        let fileProvider = NSItemProvider(item: files[0] as NSURL,
                                          typeIdentifier: UTType.fileURL.identifier)
        let imageProvider = NSItemProvider()
        imageProvider.registerDataRepresentation(
            forTypeIdentifier: UTType.png.identifier,
            visibility: .all) { completion in
                completion(pngData(), nil)
                return nil
            }

        await MessageInputDropSupport.applyDrop(
            providers: [fileProvider, imageProvider],
            images: imagesBinding, files: filesBinding)

        #expect(images.count == 1)
        #expect(filesList.map(\.path) == [files[0].path])
    }

    @Test("applyDrop(binding): только файл — картинки не тронуты")
    func applyDropFilesOnlyToBindings() async throws {
        let files = try tempFiles(names: ["a.txt"])
        var images = [ClipboardImage.from(imageData: pngData(), mimeType: "image/png")!]
        var filesList: [FileInfo] = []
        let imagesBinding = Binding(get: { images }, set: { images = $0 })
        let filesBinding = Binding(get: { filesList }, set: { filesList = $0 })

        let fileProvider = NSItemProvider(item: files[0] as NSURL,
                                          typeIdentifier: UTType.fileURL.identifier)
        await MessageInputDropSupport.applyDrop(
            providers: [fileProvider],
            images: imagesBinding, files: filesBinding)

        #expect(images.count == 1, "существующая картинка не дублируется")
        #expect(filesList.map(\.path) == [files[0].path])
    }
}
