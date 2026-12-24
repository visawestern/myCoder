import XCTest
import SwiftUI
import AppKit
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Guards the chat code spoiler against vertical truncation. The user saw a
/// block whose header said "12 строк" while the expanded body stopped after
/// seven lines with an ellipsis. A `Text` with `fixedSize(vertical: false)`
/// shrinks — and truncates — whenever it is handed a short height, and the
/// nested horizontal `ScrollView` was not forced to its content height, so a
/// stale/clipped proposal could leave half the block hidden.
final class CodeBlockSpoilerLayoutTests: XCTestCase {

    private let code = """
    # Пример: запрос к Gaia TAP (ADQL) — первые 1000 звёзд с параллаксом > 10 мас
    from astroquery.gaia import Gaia
    Gaia.MAIN_GAIA_TABLE = "gaiadr3.gaia_source"

    job = Gaia.launch_job_async(\"\"\"
        SELECT source_id, ra, dec, parallax, phot_g_mean_mag, bp_rp
        FROM gaiadr3.gaia_source
        WHERE parallax > 10
        LIMIT 1000
    \"\"\")
    df = job.get_results().to_pandas()
    df.to_parquet("gaia_sample.parquet")
    """

    private var lineCount: Int { code.components(separatedBy: "\n").count }

    /// Lower bound for a full block: 12 lines of the default 12pt monospaced
    /// font (SwiftUI uses ~15pt per line) plus the 10pt body padding. A
    /// truncated seven-line block lands around 125pt.
    private var minimumBodyHeight: CGFloat { CGFloat(lineCount) * 13 }

    private var windows: [NSWindow] = []

    override func tearDown() {
        // Detach SwiftUI while every window is still strongly retained. Do
        // not leave delayed window work for a later async XCTest's run loop.
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        windows.removeAll()
        super.tearDown()
    }

    /// SwiftUI only performs scroll-view layout inside a window, so every
    /// sample gets an offscreen window of the requested size.
    private func host<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> NSHostingView<V> {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        windows.append(window)
        return host
    }

    /// Height of the document inside the spoiler's own scroll view. The chat
    /// list is a `HostingScrollView` too, but its document is exactly as wide
    /// as the clip; a code document is sized by its content (wider than the
    /// clip for long lines, narrower when the line fits). Counting the outer
    /// chat document made the integration test pass while the spoiler was
    /// collapsed, so width-equal documents are skipped.
    private func horizontalScrollDocumentHeights(in view: NSView) -> [CGFloat] {
        var result: [CGFloat] = []
        if String(describing: type(of: view)).contains("HostingScrollView"),
           let clip = view.subviews.first(where: { $0 is NSClipView }) as? NSClipView,
           let document = clip.documentView,
           abs(document.frame.width - clip.bounds.width) > 1 {
            result.append(document.frame.height)
        }
        for sub in view.subviews { result.append(contentsOf: horizontalScrollDocumentHeights(in: sub)) }
        return result
    }

    private func tallestDocument(in host: NSView) -> CGFloat {
        horizontalScrollDocumentHeights(in: host).max() ?? 0
    }

    func testWindowFixtureUsesExplicitLifetimeWithoutAnimations() {
        _ = host(Text("fixture"), width: 200, height: 100)
        guard let window = windows.last else {
            XCTFail("Window fixture was not retained")
            return
        }
        XCTAssertFalse(window.isReleasedWhenClosed, "ARC owns the fixture; close must not release it a second time")
        XCTAssertEqual(window.animationBehavior, .none, "Window fixture must not schedule transform animations")
    }

    func testExpandedSpoilerRendersEveryLine() {
        // History spoilers are collapsed by default since d45c231; this test
        // guards the expanded body, so it must request the expanded state
        // explicitly (startsExpanded used to be the init default).
        let host = host(
            CodeBlockSpoilerView(language: "python", code: code, startsExpanded: true)
                .environment(\.codeDisplaySettings, .default),
            width: 620,
            height: 900
        )
        XCTAssertGreaterThanOrEqual(
            tallestDocument(in: host),
            minimumBodyHeight,
            "expanded spoiler must render all \(lineCount) lines"
        )
    }

    /// The regression itself: when the surrounding layout hands the spoiler a
    /// short height (the chat list can do this while a row is being re-measured
    /// mid-stream), the body must still lay out at its real height instead of
    /// truncating the code to the proposal.
    func testExpandedSpoilerIgnoresShortHeightProposal() {
        let host = host(
            VStack(spacing: 0) {
                CodeBlockSpoilerView(language: "python", code: code, startsExpanded: true)
                    .environment(\.codeDisplaySettings, .default)
            }
            .frame(height: 120, alignment: .top),
            width: 620,
            height: 900
        )
        XCTAssertGreaterThanOrEqual(
            tallestDocument(in: host),
            minimumBodyHeight,
            "a short height proposal must not truncate the code body"
        )
    }

    func testExpandedSpoilerInsideChatListRendersEveryLine() {
        let message = Message(
            role: .assistant,
            content: "Here you go:\n\n```python\n\(code)\n```\n",
            parts: [.text("Here you go:\n\n```python\n\(code)\n```\n")],
            isFinished: true
        )
        // The leading prose is markdown segment 0; the first fence is 1.
        // Seed the same window store that the real MessageRow reads on mount.
        // Своё окружение теста (книга, п. 3.4): стор спойлеров не общий.
        let environment = MainActor.assumeIsolated { AppEnvironment() }
        environment.spoilers.setExpanded(
            true,
            spoilerID: CodeBlockSpoilerView.spoilerID(textPartID: "\(message.id)#seg0", segmentIndex: 1)
        )
        let chat = ScrollView {
            LazyVStack(spacing: 16) {
                MessageRow(message: message)
                MessageRow(message: Message(role: .user, content: "thanks"))
            }
            .padding(.vertical, 16)
        }
        .environment(\.codeDisplaySettings, .default)
        .environment(environment)

        let host = host(chat, width: 820, height: 640)
        XCTAssertGreaterThanOrEqual(
            tallestDocument(in: host),
            minimumBodyHeight,
            "chat spoiler must render all \(lineCount) lines"
        )
    }

    func testSimilarFencesDoNotShareDisclosureAcrossMessagesOrWithinOnePart() {
        let store = ChatSpoilerStore()
        let first = "message-a#seg0"
        let neighborPart = "message-a#seg1"
        let second = "message-b#seg0"
        let line = "// " + String(repeating: "same text ", count: 12)
        let fence = "\(fenceStart)\(line)\n```"
        let doubleFence = "\(fence)\n\(fence)"

        XCTAssertEqual(disclosureDocuments(doubleFence, textPartID: first, store: store), 0)
        store.setExpanded(true, spoilerID: CodeBlockSpoilerView.spoilerID(textPartID: first, segmentIndex: 0))

        // Each call mounts a fresh view, as happens when revisiting a recycled row.
        XCTAssertEqual(disclosureDocuments(doubleFence, textPartID: first, store: store), 1)
        XCTAssertEqual(disclosureDocuments(fence, textPartID: neighborPart, store: store), 0)
        XCTAssertEqual(disclosureDocuments(fence, textPartID: second, store: store), 0)

        // Positive control: both blocks really render if both have been opened.
        store.setExpanded(true, spoilerID: CodeBlockSpoilerView.spoilerID(textPartID: first, segmentIndex: 1))
        XCTAssertEqual(disclosureDocuments(doubleFence, textPartID: first, store: store), 2)
    }

    func testRecreatedFenceKeepsDisclosureWhenItsInitialPrefixGrows() {
        let store = ChatSpoilerStore()
        let textPartID = "streaming-message#seg0"
        let key = CodeBlockSpoilerView.spoilerID(textPartID: textPartID, segmentIndex: 1)
        // The incomplete first snapshot is shorter than the previous 64-character
        // key prefix; growing it used to invalidate that key.
        let initial = "Prose\n\(fenceStart)// \(String(repeating: "x", count: 52))"
        let completed = initial + String(repeating: "y", count: 40) + "\n```"

        store.setExpanded(true, spoilerID: key)
        XCTAssertEqual(disclosureDocuments(initial, textPartID: textPartID, store: store), 1)
        XCTAssertEqual(disclosureDocuments(completed, textPartID: textPartID, store: store), 1)
        store.setExpanded(false, spoilerID: key)
        XCTAssertEqual(disclosureDocuments(completed, textPartID: textPartID, store: store), 0)
    }

    private var fenceStart: String { "```swift\n" }

    /// - Input: markdown, owning text part and per-window disclosure store.
    /// - Output: number of mounted wide code scroll documents.
    /// - What: exercises the production parser and Markdown view after recreation.
    /// - Dependencies: MessageRowMarkdownLogic, NSHostingView fixture.
    private func disclosureDocuments(_ markdown: String, textPartID: String, store: ChatSpoilerStore) -> Int {
        let hosted = host(
            MessageRowMarkdownView(
                segments: MessageRowMarkdownLogic.segments(from: markdown),
                textPartID: textPartID,
                spoilers: store
            )
            .environment(\.codeDisplaySettings, CodeDisplaySettings(showLineNumbers: false, wrapLongLines: false)),
            width: 250,
            height: 450
        )
        return horizontalScrollDocumentHeights(in: hosted).count
    }
}

import Testing
import Foundation
@testable import myCoder

@Suite("Код-блоки: перенос служебных тул-блоков")
struct CodeBlockWrappingTests {
    // MARK: - Перенос служебных тул-блоков (owner directive 2026-12-03)

        @Test("Тул-блок переносится по словам, горизонтального скролла нет")
        func toolBlocksWrap() {
            // Вызов инструмента приходит одной длинной строкой JSON — с gutter и
            // horizontal ScrollView он уезжал за границу панели.
            #expect(CodeBlockWrapping.shouldWrap(
                language: "tool", code: #"{"name": "write_file"}"#,
                wrapLongLines: false, showLineNumbers: true))
            #expect(CodeBlockWrapping.shouldWrap(
                language: "tool_result", code: "ok",
                wrapLongLines: false, showLineNumbers: false))
        }

        @Test("Обычный код подчиняется настройкам, а не правилу тулов")
        func regularCodeKeepsSettings() {
            let code = "let a = 1"
            // Перенос включён настройкой.
            #expect(CodeBlockWrapping.shouldWrap(
                language: "swift", code: code, wrapLongLines: true, showLineNumbers: false))
            // Выключен настройкой.
            #expect(!CodeBlockWrapping.shouldWrap(
                language: "swift", code: code, wrapLongLines: false, showLineNumbers: false))
        }

        @Test("Блок со своим gutter идёт по прежнему пути — перенос не ломает номера")
        func gutterBlockKeepsItsPath() {
            // Непронумерованный код при включённых номерах получает gutter:
            // перенос сдвинул бы номера, поэтому такой блок остаётся с прокруткой.
            #expect(!CodeBlockWrapping.shouldWrap(
                language: "swift", code: "let a = 1\nlet b = 2",
                wrapLongLines: true, showLineNumbers: true))
            // Уже встроенная нумерация (42 | код) — gutter не рисуется, и блок
            // снова подчиняется настройке переноса.
            #expect(CodeBlockWrapping.shouldWrap(
                language: "swift", code: "1 | let a = 1\n2 | let b = 2",
                wrapLongLines: true, showLineNumbers: true))
        }
    }

@MainActor
@Suite("Code spoiler gutter labels")
struct CodeBlockGutterLabelTests {
    @Test("The real gutter receives one label per logical line, including an empty line")
    func labelsFollowLogicalLines() {
        let longLine = "// " + String(repeating: "syntheticWideWord ", count: 14)
        let regular = CodeBlockSpoilerView(
            language: "swift", code: longLine + "\nlet second = 2\nlet third = 3"
        )
        #expect(regular.gutterLabels == "1\n2\n3")

        let withEmptyLine = CodeBlockSpoilerView(
            language: "swift", code: longLine + "\n\nlet third = 3\nlet fourth = 4"
        )
        #expect(withEmptyLine.gutterLabels == "1\n2\n3\n4")
    }

    @Test("Gutter preserves Foundation LF labels for CRLF, Unicode and empty edge lines",
          arguments: ["", "\n", "a\r\nb\r\n", "\n👩🏽‍💻\n\n", "e\u{301}\r\u{2028}\u{2029}", "\u{0000}\n"])
    func labelsFollowLegacySeparators(code: String) {
        let view = CodeBlockSpoilerView(language: "swift", code: code)
        let oldCount = max(1, code.components(separatedBy: "\n").count)
        #expect(view.gutterLabels == (1...oldCount).map(String.init).joined(separator: "\n"))
    }
}
