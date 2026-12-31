import AppKit
import SwiftUI
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

extension ChatScrollBridgeInstanceTests {
    @Test("resolvedScrollView: привязка к не-кандидату сбрасывается")
    func resolvedScrollViewDropsInvalidBinding() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        // Документ короче вьюпорта: view в окне, но не кандидат.
        let short = addScrollView(to: container,
                                  frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                  documentHeight: 100)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            ChatScrollBridge.shared.attach(from: short.documentView!)
            #expect(ChatScrollBridge.shared.scrollView === short)
            #expect(ChatScrollBridge.shared.resolvedScrollView() == nil)
            resetBridge()
        }
    }

    @Test("ensureMonitoring: привязывается к кандидату окна")
    func ensureMonitoringBindsWindowCandidate() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            #expect(ChatScrollBridge.shared.scrollView == nil)
            ChatScrollBridge.shared.ensureMonitoring()
            #expect(ChatScrollBridge.shared.scrollView === chat)
            #expect(ChatScrollBridge.shared.monitoringSource == "window-scan")
            #expect(ChatScrollBridge.shared.lastCommand?["ok"] as? Bool == true)
            #expect(ChatScrollBridge.shared.lastCommand?["source"] as? String == "monitor")

            // Повторный вызов при уже привязанном view — ранний return.
            let command = ChatScrollBridge.shared.lastCommand
            ChatScrollBridge.shared.ensureMonitoring()
            #expect(ChatScrollBridge.shared.scrollView === chat)
            #expect(ChatScrollBridge.shared.lastCommand?["source"] as? String
                    == command?["source"] as? String)
            resetBridge()
        }
    }

    @Test("resolvedScrollView: единственный узкий кандидат возвращается без wide")
    func resolvedScrollViewReturnsOnlyNarrowCandidate() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let narrow = addScrollView(to: container,
                                   frame: NSRect(x: 0, y: 0, width: 200, height: 600),
                                   documentHeight: 3000)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            #expect(ChatScrollBridge.shared.resolvedScrollView() === narrow)
            resetBridge()
        }
    }

    @Test("resolvedScrollView: валидная привязка сохраняется")
    func resolvedScrollViewKeepsValidBinding() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            ChatScrollBridge.shared.attach(from: chat.documentView!)

            #expect(ChatScrollBridge.shared.resolvedScrollView() === chat)
            #expect(ChatScrollBridge.shared.scrollView === chat)
            resetBridge()
        }
    }

    @Test("currentSnapshot/pinToBottom: fallback на view окна без probe")
    func snapshotAndPinFallBackToWindowView() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            // Привязка к view вне окна: рабочая ветка — резолв через окно.
            let detached = makeScrollView(documentHeight: 5000)
            ChatScrollBridge.shared.attach(from: detached.documentView!)

            let snap = ChatScrollBridge.shared.currentSnapshot()
            #expect(snap.documentHeight == 3000)

            ChatScrollBridge.shared.pinToBottom()
            #expect(chat.contentView.bounds.origin.y == 2400)
            #expect(detached.contentView.bounds.origin.y == 0)
            resetBridge()
        }
    }

    // MARK: - окно: смещение и закрепление

    @Test("setOffset: клампинг, повторный вызов и границы")
    func setOffsetClampsAndSkipsUnchanged() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let scrollView = addScrollView(to: container,
                                       frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                       documentHeight: 3000)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            ChatScrollBridge.shared.attach(from: scrollView.documentView!)

            ChatScrollBridge.shared.setOffset(1000)
            #expect(scrollView.contentView.bounds.origin.y == 1000)

            // То же значение — ранний return, смещение не меняется.
            ChatScrollBridge.shared.setOffset(1000)
            #expect(scrollView.contentView.bounds.origin.y == 1000)

            ChatScrollBridge.shared.setOffset(-50)
            #expect(scrollView.contentView.bounds.origin.y == 0)

            ChatScrollBridge.shared.setOffset(99_999)
            #expect(scrollView.contentView.bounds.origin.y == 2400)
            resetBridge()
        }
    }

    @Test("pinToBottom: прижимает, повторный вызов no-op, короткий документ no-op")
    func pinToBottomPinsAndIsIdempotent() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let tall = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        let short = addScrollView(to: container,
                                  frame: NSRect(x: 420, y: 0, width: 200, height: 600),
                                  documentHeight: 100)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            ChatScrollBridge.shared.attach(from: tall.documentView!)
            ChatScrollBridge.shared.pinToBottom()
            #expect(tall.contentView.bounds.origin.y == 2400)

            // Уже внизу — ранний return.
            ChatScrollBridge.shared.pinToBottom()
            #expect(tall.contentView.bounds.origin.y == 2400)

            // Документ короче вьюпорта: maxOffsetY == 0 → no-op.
            ChatScrollBridge.shared.attach(from: short.documentView!)
            ChatScrollBridge.shared.pinToBottom()
            #expect(short.contentView.bounds.origin.y == 0)
            resetBridge()
        }
    }

    @Test("pinToBottom: без привязки и кандидатов — no-op")
    func pinToBottomWithoutCandidate() {
        resetBridge()
        let window = makeWindow()
        _ = makeContainer(in: window)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            ChatScrollBridge.shared.pinToBottom()
            #expect(ChatScrollBridge.shared.scrollView == nil)
            resetBridge()
        }
    }

    @Test("pinToBottom: перелёт за низ после сжатия документа клампится (белый экран)")
    func pinToBottomClampsOverscroll() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            ChatScrollBridge.shared.attach(from: chat.documentView!)

            // Живой NSScrollView клампит offset при сжатии документа, поэтому
            // состояние «offset больше реального низа» воспроизводим клипом без
            // клампа — именно такой offset на мгновение видит наблюдатель, когда
            // LazyVStack пересчитал высоту стримящейся строки и документ сжался
            // уже после scrollTo.
            let document = chat.documentView!
            chat.contentView = OverscrollClipView(frame: chat.contentView.frame)
            chat.documentView = document
            chat.documentView?.frame.size.height = 1000
            chat.contentView.setBoundsOrigin(NSPoint(x: 0, y: 2400))
            #expect(ChatScrollBridge.shared.snapshot().offsetY == 2400)
            #expect(ChatScrollBridge.shared.snapshot().maxOffsetY == 400)

            ChatScrollBridge.shared.pinToBottom()
            #expect(chat.contentView.bounds.origin.y == 400)
            resetBridge()
        }
    }

    @Test("currentSnapshot: привязанный view в окне отдаёт реальные поля")
    func currentSnapshotUsesBoundWindowView() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let scrollView = addScrollView(to: container,
                                       frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                       documentHeight: 3000)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            ChatScrollBridge.shared.attach(from: scrollView.documentView!)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: 500))

            let snap = ChatScrollBridge.shared.currentSnapshot()
            #expect(snap.documentHeight == 3000)
            #expect(snap.maxOffsetY == 2400)
            #expect(snap.offsetY == 500)
            #expect(!snap.isAtBottom && !snap.isAtTop)
            resetBridge()
        }
    }

    // MARK: - сэмплы: кольцевой буфер и наблюдатель

    @Test("recordSample: кольцевой буфер 400 и onScroll на каждое изменение")
    func recordSampleTrimsAndNotifies() {
        resetBridge()
        let scrollView = makeScrollView()
        ChatScrollBridge.shared.attach(from: scrollView.documentView!)
        var observed: [CGFloat] = []
        ChatScrollBridge.shared.onScroll = { observed.append($0.offsetY) }

        for step in 1...405 {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step)))
            ChatScrollBridge.shared.recordSample()
        }

        #expect(ChatScrollBridge.shared.samples.count == 400)
        #expect(ChatScrollBridge.shared.samples.first?.offsetY == 6)
        #expect(ChatScrollBridge.shared.samples.last?.offsetY == 405)
        #expect(observed.count == 405)
        #expect(observed.last == 405)
        resetBridge()
    }

    @Test("bind: boundsDidChange рассылает сэмпл через observer")
    func boundsObserverRecordsSample() async throws {
        resetBridge()
        let scrollView = makeScrollView()
        ChatScrollBridge.shared.attach(from: scrollView.documentView!)
        let before = ChatScrollBridge.shared.samples.count
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 700))

        NotificationCenter.default.post(
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        try await Task.sleep(for: .milliseconds(300))

        #expect(ChatScrollBridge.shared.samples.count == before + 1)
        #expect(ChatScrollBridge.shared.samples.last?.offsetY == 700)
        resetBridge()
    }

    // MARK: - diagnostics

    @Test("hitChain: реальное окно — цепочка и текст под указателем")
    func hitChainWithWindowAndTextView() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let textView = NSTextView(frame: NSRect(x: 10, y: 10, width: 300, height: 200))
        textView.isEditable = true
        textView.isSelectable = true
        container.addSubview(textView)
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            let windowPoint = NSPoint(x: 50, y: 50)
            let screenPoint = window.convertPoint(toScreen: windowPoint)
            let chain = ChatScrollBridge.shared.hitChain(atScreenPoint: screenPoint)

            #expect(chain["error"] == nil)
            #expect((chain["chain"] as? [String])?.isEmpty == false)
            #expect(chain["textUnderPointer"] as? Bool == true)
            #expect(chain["hit"] as? String == "NSTextView")
            #expect(chain["screen"] is [String: Double])
            #expect(chain["local"] is [String: Double])

            // Только selectable (не editable) текст: вторая ветка условия `||`.
            let selectable = NSTextView(frame: NSRect(x: 10, y: 300, width: 300, height: 100))
            selectable.isEditable = false
            selectable.isSelectable = true
            container.addSubview(selectable)
            let selectableScreen = window.convertPoint(
                toScreen: NSPoint(x: 50, y: 350)
            )
            let selectableChain = ChatScrollBridge.shared.hitChain(
                atScreenPoint: selectableScreen
            )
            #expect(selectableChain["textUnderPointer"] as? Bool == true)
            resetBridge()
        }
    }

    @Test("hitChain: точка вне контента — hit nil и пустая цепочка")
    func hitChainOutsideContent() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        container.addSubview(NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100)))
        defer { closeWindow(window) }
        withFixtureWindow(window) {
            let screenPoint = window.convertPoint(toScreen: NSPoint(x: 5000, y: 5000))
            let chain = ChatScrollBridge.shared.hitChain(atScreenPoint: screenPoint)
            #expect(chain["hit"] as? String == "nil")
            #expect((chain["chain"] as? [String])?.isEmpty == true)
            #expect(chain["textUnderPointer"] as? Bool == false)
            resetBridge()
        }
    }


    @Test("hitChain: без окна — диагностическая ошибка, без падения")
    func hitChainWithoutWindow() {
        _ = NSApplication.shared
        let chain = ChatScrollBridge.shared.hitChain(atScreenPoint: NSPoint(x: 0, y: 0))
        #expect(chain["error"] as? String == "no window")
    }

    @Test("hitChain: без точки — текущее положение мыши")
    func hitChainDefaultPoint() {
        _ = NSApplication.shared
        let chain = ChatScrollBridge.shared.hitChain()
        // The unscoped runner may not sample the owner's mouse or any ambient
        // window. No explicit fixture is present, so the result is deterministic.
        #expect(chain["error"] as? String == "no window")
    }
}

/// Клип без клампа offset: воспроизводит мгновенное состояние после
/// `scrollTo` по оценке `LazyVStack`, когда документ уже сжался, а AppKit
/// ещё не вернул offset в реальный диапазон. Только для теста S1.
private final class OverscrollClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        proposedBounds
    }
}
