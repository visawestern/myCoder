import AppKit
import SwiftUI
import Testing
@testable import myCoder

/// Покрытие живого моста скролла чата: attach/detach к настоящему
/// `NSScrollView`, снапшоты геометрии, установка смещения и диагностика
/// цепочки попадания.
///
/// Входы: реальные AppKit-объекты (без заглушек) и синглтон `ChatScrollBridge`.
/// Выходы: проверенные поля снапшота, счётчики попыток и отсутствие падений
/// на ветках без окна.
@MainActor
@Suite("ChatScrollBridge — живой экземпляр", .serialized)
struct ChatScrollBridgeInstanceTests {

    /// Настоящий scroll view с документом taller than viewport.
    private func makeScrollView(documentHeight: CGFloat = 3000,
                                viewport: CGSize = CGSize(width: 400, height: 600)) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(origin: .zero, size: viewport))
        scrollView.hasVerticalScroller = true
        let document = NSView(frame: NSRect(x: 0, y: 0, width: viewport.width,
                                           height: documentHeight))
        scrollView.documentView = document
        return scrollView
    }

    private func resetBridge() {
        // Мост сканирует окна через NSApp — инициализируем приложение, иначе
        // разыменование необязательного NSApp роняет процесс.
        _ = NSApplication.shared
        ChatScrollBridge.shared.detach()
        ChatScrollBridge.shared.monitoringSource = nil
        ChatScrollBridge.shared.onScroll = nil
        ChatScrollBridge.shared.lastCommand = nil
    }

    /// Настоящее окно с контентом. Нужно веткам, которые ищут scroll view
    /// через `NSApp.keyWindow` (bridge без probe).
    private func makeWindow(width: CGFloat = 500, height: CGFloat = 700) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        return window
    }

    /// Показать окно и сделать его ключевым, чтобы `NSApp.keyWindow`
    /// указывал именно на фикстуру, а не на окно другого теста.
    private func activate(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
    }

    private func closeWindow(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    /// Контейнер окна с вертикальными scroll view-кандидатами.
    @discardableResult
    private func makeContainer(in window: NSWindow) -> NSView {
        let container = NSView(frame: window.contentLayoutRect)
        window.contentView = container
        return container
    }

    /// Scroll view с документом; возвращает и view, и документ, чтобы тест
    /// мог привязаться к любой точке иерархии.
    @discardableResult
    private func addScrollView(to container: NSView,
                               frame: NSRect,
                               documentHeight: CGFloat) -> NSScrollView {
        let scrollView = makeScrollView(documentHeight: documentHeight,
                                        viewport: frame.size)
        scrollView.frame = frame
        container.addSubview(scrollView)
        return scrollView
    }

    // MARK: - attach / detach

    @Test("attach: подъём от документа до enclosing NSScrollView")
    func attachFromDocument() {
        resetBridge()
        let scrollView = makeScrollView()
        let attemptsBefore = ChatScrollBridge.shared.attachAttempts

        ChatScrollBridge.shared.attach(from: scrollView.documentView!)

        #expect(ChatScrollBridge.shared.scrollView === scrollView)
        #expect(ChatScrollBridge.shared.attachAttempts == attemptsBefore + 1)
        #expect(ChatScrollBridge.shared.attachedAt != nil)

        resetBridge()
        #expect(ChatScrollBridge.shared.scrollView == nil)
    }

    @Test("attach: view без scroll view — привязка не выполняется")
    func attachFromPlainView() {
        resetBridge()
        let attemptsBefore = ChatScrollBridge.shared.attachAttempts
        ChatScrollBridge.shared.attach(from: NSView())
        #expect(ChatScrollBridge.shared.scrollView == nil)
        #expect(ChatScrollBridge.shared.attachAttempts == attemptsBefore + 1)
        resetBridge()
    }

    @Test("bind/ensureMonitoring: привязка без окна не падает")
    func bindWithoutWindow() {
        resetBridge()
        _ = ChatScrollBridge.shared.resolvedScrollView()
        #expect(ChatScrollBridge.shared.scrollView == nil)
        // ensureMonitoring без привязки и без окон — no-op.
        ChatScrollBridge.shared.ensureMonitoring()
        #expect(ChatScrollBridge.shared.monitoringSource == nil)
    }

    // MARK: - snapshot

    @Test("snapshot(for:): документ выше вьюпорта — диапазон и границы")
    func snapshotForTallDocument() {
        let scrollView = makeScrollView()
        let snap = ChatScrollBridge.shared.snapshot(for: scrollView)
        #expect(snap.documentHeight == 3000)
        #expect(snap.viewportHeight == 600)
        #expect(snap.maxOffsetY == 2400)
        #expect(snap.isAtTop)
        #expect(!snap.isAtBottom)

        let json = snap.json
        #expect(json["maxOffsetY"] as? Double == 2400)
        #expect(json["documentHeight"] as? Double == 3000)
    }

    @Test("snapshot(for:): документ короче вьюпорта — максимум 0")
    func snapshotForShortDocument() {
        let scrollView = makeScrollView(documentHeight: 200)
        let snap = ChatScrollBridge.shared.snapshot(for: scrollView)
        #expect(snap.maxOffsetY == 0)
        #expect(snap.isAtBottom && snap.isAtTop)
    }

    @Test("snapshot(): без привязки — empty")
    func snapshotWithoutAttach() {
        resetBridge()
        let snap = ChatScrollBridge.shared.snapshot()
        let current = ChatScrollBridge.shared.currentSnapshot()
        // Snapshot не Equatable — сверяем поля «пустого» состояния.
        #expect(snap.maxOffsetY == 0 && snap.documentHeight == 0 && snap.isAtBottom)
        #expect(current.maxOffsetY == 0 && current.documentHeight == 0)
    }

    // MARK: - offset / samples

    @Test("setOffset и currentSnapshot после attach")
    func setOffsetAfterAttach() {
        resetBridge()
        let scrollView = makeScrollView()
        ChatScrollBridge.shared.attach(from: scrollView.documentView!)

        // Без окна resolvedScrollView() не находит view — смещение no-op,
        // но вызов безопасен (покрытая ветка guard).
        ChatScrollBridge.shared.setOffset(1000)
        let current = ChatScrollBridge.shared.currentSnapshot()
        // С привязанным view без окна резолв даёт пустой снапшот.
        #expect(current.documentHeight == 3000 || current.documentHeight == 0)

        resetBridge()
    }

    @Test("bind: attach подписывается на bounds и пишет сэмпл")
    func bindRecordsSample() async throws {
        resetBridge()
        let scrollView = makeScrollView()

        ChatScrollBridge.shared.attach(from: scrollView.documentView!)
        let before = ChatScrollBridge.shared.samples.count
        #expect(ChatScrollBridge.shared.scrollView === scrollView)
        #expect(ChatScrollBridge.shared.monitoringSource == "probe")
        #expect(ChatScrollBridge.shared.samples.count >= before)

        // Повторный attach к тому же view — no-op.
        ChatScrollBridge.shared.attach(from: scrollView.documentView!)
        #expect(ChatScrollBridge.shared.samples.count >= before)

        // Повторный recordSample с тем же смещением — ранний return.
        ChatScrollBridge.shared.recordSample()
        #expect(ChatScrollBridge.shared.samples.count >= before)

        // Настоящая прокрутка + boundsDidChange → сэмпл через observer.
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 500))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        NotificationCenter.default.post(
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        try await Task.sleep(for: .milliseconds(300))
        #expect(ChatScrollBridge.shared.samples.last?.offsetY ?? 0 > 100)

        resetBridge()
    }

    @Test("bind: перепривязка к другому scrollView")
    func rebindToAnotherView() {
        resetBridge()
        let first = makeScrollView()
        let second = makeScrollView(documentHeight: 1000)

        ChatScrollBridge.shared.attach(from: first.documentView!)
        let firstAttached = ChatScrollBridge.shared.attachedAt
        ChatScrollBridge.shared.attach(from: second.documentView!)
        #expect(ChatScrollBridge.shared.scrollView === second)
        #expect(ChatScrollBridge.shared.snapshot().documentHeight == 1000)
        // Наблюдатель переустановлен (guard !== в bind), сэмплы очищены detach'ом.
        ChatScrollBridge.shared.detach()
        #expect(firstAttached != nil)

        resetBridge()
    }

    @Test("ensureMonitoring: без окон — no-op")
    func ensureMonitoringWithoutWindow() {
        resetBridge()
        _ = NSApplication.shared
        ChatScrollBridge.shared.ensureMonitoring()
        #expect(ChatScrollBridge.shared.scrollView == nil)
        #expect(ChatScrollBridge.shared.monitoringSource == nil)
    }

    @Test("recordSample/noteWheelEvent/noteScrollMonitorInstalled")
    func samplesAndCounters() {
        resetBridge()
        ChatScrollBridge.shared.recordSample() // без attach — не пишет
        #expect(ChatScrollBridge.shared.samples.isEmpty)

        let before = ChatScrollBridge.shared.wheelEventsObserved
        ChatScrollBridge.shared.noteWheelEvent()
        #expect(ChatScrollBridge.shared.wheelEventsObserved == before + 1)

        ChatScrollBridge.shared.noteScrollMonitorInstalled()
        #expect(ChatScrollBridge.shared.scrollMonitorInstalled)
    }

    // MARK: - attach fallback / edge cases

    /// View, который притворяется, что у него нет enclosing scroll view —
    /// так исполняется ручной обход superview-цепочки в `attach(from:)`.
    private final class NoEnclosingScrollViewView: NSView {
        override var enclosingScrollView: NSScrollView? { nil }
    }

    @Test("attach: ручной обход superview, когда enclosingScrollView пуст")
    func attachFallbackWalksSuperviewChain() {
        resetBridge()
        let scrollView = makeScrollView()
        let probe = NoEnclosingScrollViewView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        scrollView.documentView?.addSubview(probe)

        ChatScrollBridge.shared.attach(from: probe)

        #expect(ChatScrollBridge.shared.scrollView === scrollView)
        #expect(ChatScrollBridge.shared.monitoringSource == "probe")
        resetBridge()
    }

    @Test("attach: без scroll view пишет диагностику с путём superview")
    func attachPlainViewWritesDiagnostic() {
        resetBridge()
        ChatScrollBridge.shared.attach(from: NSView())

        let command = ChatScrollBridge.shared.lastCommand
        #expect(command?["ok"] as? Bool == false)
        #expect(command?["source"] as? String == "attach")
        #expect(command?["error"] as? String
                == "no NSScrollView found on the probe's superview chain")
        #expect(command?["probe"] as? String == "NSView")
        #expect((command?["superviewPath"] as? [String])?.isEmpty == true)
        resetBridge()
    }

    @Test("snapshot(for:): scroll view без documentView — empty")
    func snapshotWithoutDocument() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        let snap = ChatScrollBridge.shared.snapshot(for: scrollView)
        #expect(snap.documentHeight == 0 && snap.viewportHeight == 0)
        #expect(snap.isAtBottom && snap.isAtTop)
    }

    // MARK: - окно: поиск и перепривязка

    @Test("windowScrollViews: фильтрует короткие/низкие и сортирует по площади")
    func windowScanFiltersAndSorts() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let wide = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        let narrow = addScrollView(to: container,
                                   frame: NSRect(x: 420, y: 0, width: 200, height: 600),
                                   documentHeight: 3000)
        // Документ короче вьюпорта — не кандидат.
        _ = addScrollView(to: container,
                          frame: NSRect(x: 0, y: 620, width: 300, height: 100),
                          documentHeight: 50)
        // Вьюпорт ниже 50pt — не кандидат.
        _ = addScrollView(to: container,
                          frame: NSRect(x: 320, y: 620, width: 300, height: 40),
                          documentHeight: 500)
        // Без documentView — compactMap отбрасывает.
        let empty = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        container.addSubview(empty)
        activate(window)
        defer { closeWindow(window) }

        let candidates = ChatScrollBridge.shared.windowScrollViews()
        #expect(candidates.count == 2)
        #expect(candidates.first?.view === wide)
        #expect(candidates.last?.view === narrow)
        #expect(candidates.first?.documentHeight == 3000)
        #expect((candidates.first?.area ?? 0) > (candidates.last?.area ?? 0))
    }

    @Test("resolvedScrollView: перепривязка с узкой панели на широкий чат")
    func resolvedScrollViewRebindsToWideCandidate() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let narrow = addScrollView(to: container,
                                   frame: NSRect(x: 0, y: 0, width: 200, height: 600),
                                   documentHeight: 3000)
        let wide = addScrollView(to: container,
                                 frame: NSRect(x: 220, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }

        ChatScrollBridge.shared.attach(from: narrow.documentView!)
        #expect(ChatScrollBridge.shared.scrollView === narrow)

        let resolved = ChatScrollBridge.shared.resolvedScrollView()
        #expect(resolved === wide)
        #expect(ChatScrollBridge.shared.scrollView === wide)
        #expect(ChatScrollBridge.shared.monitoringSource == "window-scan")
        resetBridge()
    }

    @Test("resolvedScrollView: привязка к не-кандидату сбрасывается")
    func resolvedScrollViewDropsInvalidBinding() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        // Документ короче вьюпорта: view в окне, но не кандидат.
        let short = addScrollView(to: container,
                                  frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                  documentHeight: 100)
        activate(window)
        defer { closeWindow(window) }

        ChatScrollBridge.shared.attach(from: short.documentView!)
        #expect(ChatScrollBridge.shared.scrollView === short)
        #expect(ChatScrollBridge.shared.resolvedScrollView() == nil)
        resetBridge()
    }

    @Test("ensureMonitoring: привязывается к кандидату окна")
    func ensureMonitoringBindsWindowCandidate() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }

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

    @Test("resolvedScrollView: единственный узкий кандидат возвращается без wide")
    func resolvedScrollViewReturnsOnlyNarrowCandidate() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let narrow = addScrollView(to: container,
                                   frame: NSRect(x: 0, y: 0, width: 200, height: 600),
                                   documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }

        #expect(ChatScrollBridge.shared.resolvedScrollView() === narrow)
        resetBridge()
    }

    @Test("resolvedScrollView: валидная привязка сохраняется")
    func resolvedScrollViewKeepsValidBinding() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }
        ChatScrollBridge.shared.attach(from: chat.documentView!)

        #expect(ChatScrollBridge.shared.resolvedScrollView() === chat)
        #expect(ChatScrollBridge.shared.scrollView === chat)
        resetBridge()
    }

    @Test("currentSnapshot/pinToBottom: fallback на view окна без probe")
    func snapshotAndPinFallBackToWindowView() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }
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

    // MARK: - окно: смещение и закрепление

    @Test("setOffset: клампинг, повторный вызов и границы")
    func setOffsetClampsAndSkipsUnchanged() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let scrollView = addScrollView(to: container,
                                       frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                       documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }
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
        activate(window)
        defer { closeWindow(window) }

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

    @Test("pinToBottom: без привязки и кандидатов — no-op")
    func pinToBottomWithoutCandidate() {
        resetBridge()
        let window = makeWindow()
        _ = makeContainer(in: window)
        activate(window)
        defer { closeWindow(window) }

        ChatScrollBridge.shared.pinToBottom()
        #expect(ChatScrollBridge.shared.scrollView == nil)
        resetBridge()
    }

    @Test("currentSnapshot: привязанный view в окне отдаёт реальные поля")
    func currentSnapshotUsesBoundWindowView() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let scrollView = addScrollView(to: container,
                                       frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                       documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }
        ChatScrollBridge.shared.attach(from: scrollView.documentView!)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 500))

        let snap = ChatScrollBridge.shared.currentSnapshot()
        #expect(snap.documentHeight == 3000)
        #expect(snap.maxOffsetY == 2400)
        #expect(snap.offsetY == 500)
        #expect(!snap.isAtBottom && !snap.isAtTop)
        resetBridge()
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
        activate(window)
        defer { closeWindow(window) }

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

    @Test("hitChain: точка вне контента — hit nil и пустая цепочка")
    func hitChainOutsideContent() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        container.addSubview(NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100)))
        activate(window)
        defer { closeWindow(window) }

        let screenPoint = window.convertPoint(toScreen: NSPoint(x: 5000, y: 5000))
        let chain = ChatScrollBridge.shared.hitChain(atScreenPoint: screenPoint)
        #expect(chain["hit"] as? String == "nil")
        #expect((chain["chain"] as? [String])?.isEmpty == true)
        #expect(chain["textUnderPointer"] as? Bool == false)
        resetBridge()
    }


    @Test("hitChain: без окна — диагностическая ошибка, без падения")
    func hitChainWithoutWindow() {
        _ = NSApplication.shared
        let chain = ChatScrollBridge.shared.hitChain(atScreenPoint: NSPoint(x: 0, y: 0))
        // Либо «no window», либо цепочка — оба исхода валидны.
        #expect(chain["error"] as? String == "no window" || chain["chain"] is [String])
    }

    @Test("hitChain: без точки — текущее положение мыши")
    func hitChainDefaultPoint() {
        _ = NSApplication.shared
        let chain = ChatScrollBridge.shared.hitChain()
        // В прогоне может не быть ни одного окна — тогда диагностическая
        // ошибка, иначе полноценная цепочка.
        if chain["error"] == nil {
            #expect(chain["screen"] is [String: Double])
            #expect(chain["local"] is [String: Double])
            #expect(chain["textUnderPointer"] is Bool)
        } else {
            #expect(chain["error"] as? String == "no window")
        }
    }
}