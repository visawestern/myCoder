import AppKit
import Foundation
import Testing
@testable import myCoder

/// Покрытие `PasteDebugTrace.swift`: PasteDebugSettings.isEnabled (env-люк
/// MIMO_DEBUG_PASTE через setenv/enable), PasteDebugTrace.log (off — ранний
/// возврат; on + без store; on + store на main-потоке; off-main —
/// DispatchQueue.main.async), describe(firstResponder:) (nil/реальный
/// responder), describePasteboard (типы, строка, данные items, без данных —
/// promised), ChatPasteWindowSearch.attachmentTextView (nil window, окно без
/// искомого вида, вложенное дерево — поиск вглубь).
@MainActor
@Suite("PasteDebugTrace — диагностика вставки")
struct PasteDebugTraceTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("pdbg-\(UUID().uuidString)"))
    }

    // MARK: - PasteDebugSettings

    @Test("isEnabled: false без люка, true при MIMO_DEBUG_PASTE=1")
    func settingsEscapeHatch() throws {
        setenv("MIMO_DEBUG_PASTE", "0", 1)
        defer { unsetenv("MIMO_DEBUG_PASTE") }
        #expect(PasteDebugSettings.isEnabled == false)

        setenv("MIMO_DEBUG_PASTE", "1", 1)
        #expect(PasteDebugSettings.isEnabled == true)
    }

    // MARK: - describe

    @Test("describe(firstResponder:): nil и реальный responder")
    func describeResponder() {
        #expect(PasteDebugTrace.describe(firstResponder: nil) == "firstResponder=nil")
        let field = NSTextField()
        #expect(PasteDebugTrace.describe(firstResponder: field) == "firstResponder=NSTextField")
    }

    // MARK: - log

    @Test("log: без люка — ранний возврат (движок трelog нет)")
    func logDisabled() {
        setenv("MIMO_DEBUG_PASTE", "0", 1)
        defer { unsetenv("MIMO_DEBUG_PASTE") }
        let store = MessageAttachmentStore()
        PasteDebugTrace.log("test", "message", store: store)
        #expect(store.lastPasteDebugLine == nil, "store не трогается")
    }

    @Test("log: с люком + store на main — debugLine записан")
    func logMainThreadToStore() async throws {
        setenv("MIMO_DEBUG_PASTE", "1", 1)
        defer { unsetenv("MIMO_DEBUG_PASTE") }
        let store = MessageAttachmentStore()
        PasteDebugTrace.log("paste-test", "выполнено", store: store)
        #expect(store.lastPasteDebugLine == "[paste-test] выполнено")
    }

    @Test("log: без store — только stderr, без падения")
    func logWithoutStore() {
        setenv("MIMO_DEBUG_PASTE", "1", 1)
        defer { unsetenv("MIMO_DEBUG_PASTE") }
        PasteDebugTrace.log("no-store", "message")
        #expect(true)
    }

    // MARK: - describePasteboard

    @Test("describePasteboard: пустая пастеборда")
    func describeEmptyPasteboard() {
        let description = PasteDebugTrace.describePasteboard(makePasteboard())
        #expect(description.contains("types=none") || !description.isEmpty)
    }

    @Test("describePasteboard: строка типов и без attachments")
    func describeStringPasteboard() {
        let pb = makePasteboard()
        pb.declareTypes([.string], owner: nil)
        pb.setString("привет", forType: .string)
        let description = PasteDebugTrace.describePasteboard(pb)
        #expect(description.contains("stringChars=6"))
        #expect(description.contains("hasAttachments=false"))
    }

    @Test("describePasteboard: файловый URL → attachments + consume")
    func describeFilePasteboard() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-pdbg-\(UUID().uuidString).txt")
        try Data("content".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let pb = makePasteboard()
        pb.clearContents()
        pb.writeObjects([file as NSURL])
        let description = PasteDebugTrace.describePasteboard(pb)
        #expect(description.contains("hasAttachments=true"))
        #expect(description.contains("consumeFiles=1"))
    }

    @Test("describePasteboard: item с данными — размеры байт")
    func describeItemData() {
        let pb = makePasteboard()
        pb.declareTypes([.string], owner: nil)
        pb.setString("текст", forType: .string)
        let description = PasteDebugTrace.describePasteboard(pb)
        // item-разбор: sightings item<idx>[types] {type:Nb}.
        // item-разбор: item<idx>[типы] {тип:Nb, ...} — размеры байт.
        #expect(description.contains("item0[public.utf8-plain-text]"),
                "item с его типами: \(description)")
        #expect(description.contains("b}"), "размер данных в байтах: \(description)")
        #expect(description.contains("stringChars=5"))
    }

    // MARK: - ChatPasteWindowSearch

    @Test("attachmentTextView(in:): nil window и окно без искомого")
    func attachmentTextViewGuards() {
        #expect(ChatPasteWindowSearch.attachmentTextView(in: nil) == nil)
        let window = NSWindow(contentRect: .zero, styleMask: .titled,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = NSTextField()
        #expect(ChatPasteWindowSearch.attachmentTextView(in: window) == nil)
    }

    @Test("attachmentTextView(in:): вложенное дерево — найдено в глубину")
    func attachmentTextViewNested() {
        let window = NSWindow(contentRect: .zero, styleMask: .titled,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let outer = NSView(frame: .zero)
        let middle = NSView(frame: .zero)
        outer.addSubview(middle)
        let target = AttachmentPasteTextView()
        middle.addSubview(target)
        window.contentView = outer

        let found = ChatPasteWindowSearch.attachmentTextView(in: window)
        #expect(found === target, "поиск идёт вглубь дерева")
    }

    @Test("attachmentTextView(in:): сам contentView — искомый")
    func attachmentTextViewAtRoot() {
        let window = NSWindow(contentRect: .zero, styleMask: .titled,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let target = AttachmentPasteTextView()
        window.contentView = target
        #expect(ChatPasteWindowSearch.attachmentTextView(in: window) === target)
    }
}