import AppKit
import Foundation
import SwiftUI

/// Pure offset math for the chat scroller. Kept separate from AppKit so the
/// clamping rules (the part that decides whether a wheel tick can move at all)
/// are covered by tests.
enum ChatScrollMath {
    /// Target offset for a relative scroll, clamped to the real content range.
    /// A negative result would bounce past the top; anything past `maxOffset`
    /// would be clamped by NSScrollView anyway, but doing it here lets the API
    /// report the applied delta honestly instead of echoing the requested one.
    /// - Input: текущий offset, дельта прокрутки, реальный максимум.
    /// - Output: offset в диапазоне 0…maxOffset.
    /// - What: чистое клампирование относительной прокрутки.
    /// - Dependencies: нет.
    static func targetOffset(current: CGFloat, delta: CGFloat, maxOffset: CGFloat) -> CGFloat {
        let maxY = max(0, maxOffset)
        return min(max(0, current + delta), maxY)
    }

    /// - Input: высота документа и высота вьюпорта.
    /// - Output: максимальный offset прокрутки (не меньше нуля).
    /// - What: чистая арифметика реального низа документа.
    /// - Dependencies: нет.
    static func maxOffset(contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        max(0, contentHeight - viewportHeight)
    }

    static func isAtBottom(offset: CGFloat, maxOffset: CGFloat, slack: CGFloat = 0) -> Bool {
        offset >= max(0, maxOffset) - slack
    }

    static func isAtTop(offset: CGFloat, slack: CGFloat = 1) -> Bool {
        offset <= slack
    }

    /// Нужно ли прижать ленту к низу.
    ///
    /// Обычный случай — offset выше реального низа. Второй случай — перелёт
    /// ЗА низ: `scrollTo` по оценке `LazyVStack` уехал дальше, а документ
    /// затем сжался (стримящаяся строка оказалась короче оценки). Сырой
    /// `isAtBottom` считает такой offset «уже внизу», поэтому прижатие
    /// пропускалось, и вьюпорт оставался ниже контента — пустой белый экран
    /// (owner report 2026-12-13).
    /// - Input: текущий offset и реальный максимум.
    /// - Output: true, если offset вне диапазона низа (выше или ниже него).
    /// - What: детекция и недолёта, и перелёта за низ.
    /// - Dependencies: нет.
    static func needsPin(offset: CGFloat, maxOffset: CGFloat, slack: CGFloat = 2) -> Bool {
        let maxY = max(0, maxOffset)
        return offset < maxY - slack || offset > maxY + 0.5
    }

    /// Целевой offset прижатия к низу или nil, если прижимать нечего.
    /// Цель всегда клампится в реальный диапазон документа — перелёт за низ
    /// возвращается к `maxOffset`, а не остаётся за контентом.
    /// - Input: текущий offset и реальный максимум.
    /// - Output: maxOffset для прижатия или nil при no-op.
    /// - What: клампированная цель прижатия.
    /// - Dependencies: `needsPin`.
    static func pinTarget(offset: CGFloat, maxOffset: CGFloat, slack: CGFloat = 2) -> CGFloat? {
        guard needsPin(offset: offset, maxOffset: maxOffset, slack: slack) else { return nil }
        return max(0, maxOffset)
    }

    /// Offset for following the latest answer. Input is the latest message's
    /// bottom in content coordinates, viewport size and the real scroll range;
    /// output keeps that bottom on the 80% reading line (20% of the viewport
    /// stays free below it), otherwise clamps to the document. Depends on no
    /// UI state.
    static func followedOffset(latestContentBottom: CGFloat,
                               viewportHeight: CGFloat,
                               maxOffset: CGFloat,
                               readingLineRatio: CGFloat = 0.8) -> CGFloat {
        let line = latestContentBottom - viewportHeight * readingLineRatio
        return min(max(0, line), max(0, maxOffset))
    }

    /// Followed offset derived from the LIVE document height instead of a
    /// remembered row frame.
    ///
    /// The row-frame variant goes stale the moment `LazyVStack` unmaterializes
    /// the last row (the reader scrolled away): the remembered bottom then
    /// points at an old message, and the chat treats the region around it as
    /// "pinned to the newest content" and yanks the reader back (owner report
    /// 2026-12-03: cannot scroll up past the second message at all). The
    /// document height is always fresh, and because the bottom padding is
    /// exactly the 20% reading cushion the line coincides with the real bottom
    /// offset.
    static func followedOffset(documentHeight: CGFloat,
                               viewportHeight: CGFloat,
                               maxOffset: CGFloat,
                               readingLineRatio: CGFloat = 0.8) -> CGFloat {
        guard documentHeight > 0, viewportHeight > 0 else { return max(0, maxOffset) }
        return followedOffset(
            latestContentBottom: documentHeight,
            viewportHeight: viewportHeight,
            maxOffset: maxOffset,
            readingLineRatio: readingLineRatio
        )
    }

    /// Whether the viewport is pinned, decided on live geometry only.
    static func isFollowingDocumentBottom(offsetY: CGFloat,
                                          documentHeight: CGFloat,
                                          viewportHeight: CGFloat,
                                          maxOffset: CGFloat,
                                          slack: CGFloat = 1) -> Bool {
        guard documentHeight > 0, viewportHeight > 0 else { return false }
        let target = followedOffset(
            documentHeight: documentHeight,
            viewportHeight: viewportHeight,
            maxOffset: maxOffset
        )
        return offsetY >= target - slack
    }

    /// Whether a changed document height needs a fresh follow offset. Input is
    /// the previous pin and old/new range; output is true for both growth and
    /// replacement/shrink, but never while the reader browses older content.
    static func shouldReanchorFollowedContent(wasPinned: Bool,
                                               oldMaxOffset: CGFloat,
                                               newMaxOffset: CGFloat) -> Bool {
        wasPinned && abs(newMaxOffset - oldMaxOffset) > 1
    }

    /// Whether the viewport is pinned to the newest content.
    ///
    /// Raw `isAtBottom` is not enough: the chat keeps trailing views below the
    /// last message (the "Generating…" indicator, the bottom anchor, the scroll
    /// probe), so `maxOffset` sits below the followed offset while an answer
    /// streams. Checking against the reading line keeps the pin true through a
    /// whole stream, while any upward move past it clears the pin immediately.
    static func isFollowingLatest(offsetY: CGFloat,
                                  latestContentBottom: CGFloat,
                                  viewportHeight: CGFloat,
                                  maxOffset: CGFloat,
                                  slack: CGFloat = 1) -> Bool {
        guard latestContentBottom > 0, viewportHeight > 0 else { return false }
        let target = followedOffset(
            latestContentBottom: latestContentBottom,
            viewportHeight: viewportHeight,
            maxOffset: maxOffset
        )
        return offsetY >= target - slack
    }
}

/// One observed scroll position (recorded on every clip-view bounds change).
struct ChatScrollSample: Equatable {
    let at: Date
    let offsetY: CGFloat
    let maxOffsetY: CGFloat
}

/// Live handle to the chat's `NSScrollView`.
///
/// SwiftUI's `ScrollView` exposes neither its scroll view nor its offset, so
/// the local API and the scroll diagnostics need a bridge: a zero-size probe
/// inside the scroll content climbs to the enclosing `NSScrollView` and
/// registers it here. Nothing in this class publishes SwiftUI state — samples
/// are written to a plain array so observing the scroll cannot invalidate the
/// view tree (the old preference-based reporters did exactly that on every
/// frame and made long chats stutter).
@MainActor
final class ChatScrollBridge {
    static let shared = ChatScrollBridge()

    private init() {}

    private(set) weak var scrollView: NSScrollView?
    private(set) var attachedAt: Date?
    private(set) var attachAttempts = 0
    var monitoringSource: String?
    private var boundsObserver: NSObjectProtocol?
    var anchorJumper: ((String, UnitPoint) -> Void)?
    /// Called on every real offset/content change. This is the cheap
    /// replacement for per-frame SwiftUI geometry preferences: one AppKit
    /// bounds notification, and the view only mutates state when a derived
    /// value (at-bottom flag, current message id) actually changes.
    var onScroll: ((Snapshot) -> Void)?

    /// Ring buffer of the last clip-view positions. `GET /api/scroll?samples=1`
    /// returns it, which makes a "stopped and then jumped" symptom visible as a
    /// long flat run followed by one large delta.
    private(set) var samples: [ChatScrollSample] = []
    private let sampleLimit = 400
    var lastCommand: [String: Any]?
    /// Wheel events observed by the app's own local monitor (installed by
    /// ChatPanelView). Lets the diagnostics confirm that a reproduction posted
    /// events that actually reached the app.
    var wheelEventsObserved = 0
    var scrollMonitorInstalled = false
    /// Последний жест прокрутки пользователя над лентой (колесо, трекпад,
    /// API-команда). Отличает «пользователь ушёл вверх» от сдвигов
    /// раскладки (C1, 2026-12-12).
    var lastUserScrollAt: Date?
    /// Идёт live-scroll AppKit (трекпад или перетаскивание ползунка).
    var isLiveScrolling = false
    /// Вызывается синхронно при изменении высоты документа или вьюпорта:
    /// панель прижимает ленту к низу, пока следование включено (C2).
    var onGeometryChange: (() -> Void)?
    /// Приёмник AppKit-уведомлений о кадрах и live-scroll (C2).
    var notificationSink: ChatScrollNotificationSink?
    /// Документ, на кадр которого подписан приёмник.
    weak var observedDocumentView: NSView?
    /// W1 (2026-12-12): якорь подгрузки старой страницы сверху — высота
    /// документа и offset до вставки. Компенсируется синхронно на смене
    /// кадра документа, до отрисовки (см. ChatScrollBridge+Follow).
    var prependAnchor: ChatPrependAnchor?
    /// Якорь по строке (как `saveVisible` в Telegram macOS): какая строка
    /// была видна и на какой высоте вьюпорта. Добивает остаток, если прирост
    /// высоты документа включал не только вставку сверху (стрим внизу).
    var prependRowAnchor: ChatPrependRowAnchor?
    /// Компенсация по высоте уже применена — можно сверять строку.
    var prependCompensated = false

    func noteWheelEvent() {
        wheelEventsObserved += 1
    }

    func noteScrollMonitorInstalled() {
        scrollMonitorInstalled = true
    }

    /// Diagnostic: what view is under the pointer (or under a given screen
    /// point)? Used to find who intercepts scroll-wheel events.
    func hitChain(atScreenPoint screenPoint: NSPoint? = nil) -> [String: Any] {
        let point = screenPoint ?? NSEvent.mouseLocation
        // Headless/CLI-контекст (SwiftPM-тесты): `NSApp` там nil, и обращение
        // к IUO роняло бы процесс фатально — API отвечает ошибкой вместо краша.
        guard let app = NSApp,
              let window = app.keyWindow
                ?? app.mainWindow
                ?? app.windows.first(where: { $0.isVisible }),
              let content = window.contentView else {
            return ["error": "no window"]
        }
        let windowPoint = window.convertPoint(fromScreen: point)
        let local = content.convert(windowPoint, from: nil)
        let hit = content.hitTest(local)
        var chain: [String] = []
        var textUnderPointer = false
        var current: NSView? = hit
        while let view = current {
            chain.append(String(describing: type(of: view)))
            if let textView = view as? NSTextView,
               (textView.isEditable || textView.isSelectable) {
                textUnderPointer = true
            }
            current = view.superview
        }
        return [
            "screen": ["x": Double(point.x), "y": Double(point.y)],
            "local": ["x": Double(local.x), "y": Double(local.y)],
            "hit": hit.map { String(describing: type(of: $0)) } ?? "nil",
            "textUnderPointer": textUnderPointer,
            "chain": chain
        ]
    }

    // MARK: - Attachment

    /// Walk up from a view that lives inside the chat content until the
    /// enclosing NSScrollView is found. Called from the probe on insertion.
    /// Uses AppKit's `enclosingScrollView` first (it knows the real hierarchy);
    /// the manual walk is a fallback for hosting-view layouts where that
    /// property is not populated yet.
    func attach(from view: NSView) {
        attachAttempts += 1
        if let scrollView = view.enclosingScrollView {
            bind(scrollView)
            return
        }
        var candidate: NSView? = view.superview
        var path: [String] = []
        while let current = candidate {
            path.append(String(describing: type(of: current)))
            if let scrollView = current as? NSScrollView {
                bind(scrollView)
                return
            }
            candidate = current.superview
        }
        lastCommand = [
            "ok": false,
            "source": "attach",
            "error": "no NSScrollView found on the probe's superview chain",
            "probe": String(describing: type(of: view)),
            "superviewPath": path
        ]
    }

    private func bind(_ scrollView: NSScrollView) {
        guard self.scrollView !== scrollView else { return }
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
        self.scrollView = scrollView
        monitoringSource = "probe"
        attachedAt = Date()
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.recordSample() }
        }
        observeFollowSignals(of: scrollView)
        recordSample()
    }

    func detach() {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
        boundsObserver = nil
        stopObservingFollowSignals()
        scrollView = nil
        samples.removeAll()
        attachedAt = nil
    }

    /// The ScrollViewReader proxy lets the API jump to a row by id (message
    /// anchors), which raw NSScrollView offsets cannot resolve.
    func registerAnchorJumper(_ jump: @escaping (String, UnitPoint) -> Void) {
        anchorJumper = jump
    }

    func clearAnchorJumper() {
        anchorJumper = nil
    }

    // MARK: - State

    struct Snapshot {
        var offsetY: CGFloat
        var maxOffsetY: CGFloat
        var viewportHeight: CGFloat
        var documentHeight: CGFloat
        var isAtBottom: Bool
        var isAtTop: Bool

        static let empty = Snapshot(
            offsetY: 0,
            maxOffsetY: 0,
            viewportHeight: 0,
            documentHeight: 0,
            isAtBottom: true,
            isAtTop: true
        )

        var json: [String: Any] {
            [
                "offsetY": Double(offsetY),
                "maxOffsetY": Double(maxOffsetY),
                "viewportHeight": Double(viewportHeight),
                "documentHeight": Double(documentHeight),
                "isAtBottom": isAtBottom,
                "isAtTop": isAtTop
            ]
        }
    }

    func snapshot(for scrollView: NSScrollView) -> Snapshot {
        guard let document = scrollView.documentView else { return .empty }
        let clip = scrollView.contentView
        let viewport = clip.bounds.height
        let documentHeight = document.frame.height
        let maxOffsetY = ChatScrollMath.maxOffset(
            contentHeight: documentHeight,
            viewportHeight: viewport
        )
        let offsetY = clip.bounds.origin.y
        return Snapshot(
            offsetY: offsetY,
            maxOffsetY: maxOffsetY,
            viewportHeight: viewport,
            documentHeight: documentHeight,
            isAtBottom: ChatScrollMath.isAtBottom(offset: offsetY, maxOffset: maxOffsetY),
            isAtTop: ChatScrollMath.isAtTop(offset: offsetY)
        )
    }

    func snapshot() -> Snapshot {
        guard let scrollView else { return .empty }
        return snapshot(for: scrollView)
    }

    /// Текущая позиция скролла (для расчёта видимой строки и компенсации
    /// высоты при подгрузке истории).
    func currentSnapshot() -> Snapshot {
        if let scrollView, scrollView.window != nil {
            return snapshot(for: scrollView)
        }
        guard let resolved = resolvedScrollView() else { return .empty }
        return snapshot(for: resolved)
    }

    /// Поставить смещение напрямую, без SwiftUI-анимации и без записи в лог.
    /// Используется для компенсации вставки старых сообщений: контент
    /// добавляется сверху, а вьюпорт должен остаться на том же тексте.
    func setOffset(_ offset: CGFloat) {
        // Prefer the already-bound view: this runs inside a layout pass, and a
        // window-tree scan on every prepend would itself cost frames.
        guard let scrollView = (self.scrollView?.window != nil ? self.scrollView : resolvedScrollView()) else {
            return
        }
        let clip = scrollView.contentView
        let maxY = snapshot(for: scrollView).maxOffsetY
        let target = min(max(0, offset), maxY)
        guard abs(clip.bounds.origin.y - target) > 0.01 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Прижать ленту к низу, если она уже не там. Прямая установка offset
    /// дешевле `ScrollViewProxy.scrollTo` и не вызывает перестройку дерева
    /// вью на каждый чанк стриминга.
    ///
    /// Перелёт за низ тоже клампится (S1, 2026-12-13): после `scrollTo` по
    /// оценке `LazyVStack` документ может сжаться, offset останется больше
    /// `maxOffset`, сырой `isAtBottom` скажет «внизу» — и белый экран ниже
    /// контента не чинился. `pinTarget` возвращает реальный низ и в этом
    /// случае.
    /// - Input: нет (берёт привязанный scroll view и живой снапшот).
    /// - Output: нет; ставит клампированный offset низа, если нужно.
    /// - What: прижатие к реальному низу без перелёта за контент.
    /// - Dependencies: `ChatScrollMath.pinTarget`.
    func pinToBottom() {
        guard let scrollView = (self.scrollView?.window != nil ? self.scrollView : resolvedScrollView()) else {
            return
        }
        let snap = snapshot(for: scrollView)
        guard let target = ChatScrollMath.pinTarget(offset: snap.offsetY, maxOffset: snap.maxOffsetY) else {
            return
        }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - Window fallback

    /// When no probe has attached (e.g. the lazy stack has not materialized
    /// the bottom sentinel yet), find the most likely chat scroll view by
    /// scanning the key window's view tree. The chat scroll view is the
    /// largest visible vertical scroll container. This keeps the API usable
    /// in every scroll position — the probe remains the preferred source.
    func windowScrollViews() -> [(view: NSScrollView, area: CGFloat, documentHeight: CGFloat, frame: CGRect)] {
        // Headless/CLI-контекст (SwiftPM-тесты): `NSApp` там nil, и обращение
        // к IUO роняло бы процесс фатально — API отвечает ошибкой вместо краша.
        guard let app = NSApp,
              let window = app.keyWindow
                ?? app.mainWindow
                ?? app.windows.first(where: { $0.isVisible }) else {
            return []
        }
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scrollView = view as? NSScrollView {
                found.append(scrollView)
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        if let contentView = window.contentView {
            walk(contentView)
        }
        return found.compactMap { scrollView in
            guard let document = scrollView.documentView else { return nil }
            let viewport = scrollView.contentView.bounds.height
            let documentHeight = document.frame.height
            guard viewport > 50, documentHeight > viewport + 1 else { return nil }
            let frame = scrollView.frame
            let area = frame.width * viewport
            return (scrollView, area, documentHeight, frame)
        }
        .sorted { $0.area > $1.area }
    }

    func resolvedScrollView() -> NSScrollView? {
        let candidates = windowScrollViews()
        let wide = candidates.first(where: { $0.frame.width >= 400 })
        if let current = scrollView, current.window != nil {
            // If a wider chat scroll view exists and we are bound to a narrow
            // sidebar (or any smaller candidate), rebind to the chat view.
            if let wide, current !== wide.view {
                bind(wide.view)
                monitoringSource = "window-scan"
                return wide.view
            }
            let stillValid = candidates.contains { $0.view === current }
            if stillValid {
                return current
            }
        }
        if let wide {
            return wide.view
        }
        return candidates.first?.view
    }

    /// Ensure the sample recorder is attached to the resolved scroll view. The
    /// probe is preferred; when it has not attached (e.g. the lazy stack has
    /// not materialized), bind the window-scanned candidate so wheel
    /// reproductions record offset samples too.
    func ensureMonitoring() {
        guard scrollView == nil else { return }
        guard let resolved = resolvedScrollView() else { return }
        bind(resolved)
        monitoringSource = "window-scan"
        lastCommand = [
            "ok": true,
            "source": "monitor",
            "note": "bound via window-scan (probe did not attach)",
            "documentHeight": Double(snapshot(for: resolved).documentHeight)
        ]
    }

    func recordSample() {
        guard let boundScrollView = scrollView else { return }
        // SwiftUI может заменить documentView — подписка на его кадр
        // переезжает вместе с ним (C2).
        if boundScrollView.documentView !== observedDocumentView {
            observeFollowSignals(of: boundScrollView)
        }
        let current = snapshot()
        if let last = samples.last,
           last.offsetY == current.offsetY,
           last.maxOffsetY == current.maxOffsetY {
            return
        }
        samples.append(ChatScrollSample(
            at: Date(),
            offsetY: current.offsetY,
            maxOffsetY: current.maxOffsetY
        ))
        if samples.count > sampleLimit {
            samples.removeFirst(samples.count - sampleLimit)
        }
        onScroll?(current)
    }

}

/// Zero-size probe placed inside the chat `ScrollView` content. On insertion
/// it climbs to the enclosing NSScrollView and hands it to the bridge.
struct ChatScrollProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ChatScrollProbeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        ChatScrollBridge.shared.attach(from: nsView)
    }
}

final class ChatScrollProbeView: NSView {
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { .zero }

    private func retryAttach() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            let attached = ChatScrollBridge.shared.scrollView != nil
            guard !attached else { return }
            ChatScrollBridge.shared.attach(from: self)
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard superview != nil else { return }
        Task { @MainActor in
            ChatScrollBridge.shared.attach(from: self)
        }
        retryAttach()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        Task { @MainActor in
            ChatScrollBridge.shared.attach(from: self)
        }
        retryAttach()
    }
}
