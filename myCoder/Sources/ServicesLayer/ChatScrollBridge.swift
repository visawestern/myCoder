import AppKit
import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
/// Pure offset math for the chat scroller. Kept separate from AppKit so the
/// clamping rules (the part that decides whether a wheel tick can move at all)
/// are covered by tests.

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
package final class ChatScrollBridge {
    /// Общий экземпляр процесса (книга, п. 3.4): у приложения одна лента чата,
    /// её `NSScrollView` регистрируется из AppKit-представления, где нет
    /// `AppState`; в мосте нет наблюдаемого состояния SwiftUI.
    package static let shared = ChatScrollBridge()

    private init() {}

    private(set) weak var scrollView: NSScrollView?
    private(set) var attachedAt: Date?
    private(set) var attachAttempts = 0
    package var monitoringSource: String?
    private var boundsObserver: NSObjectProtocol?
    package var anchorJumper: ((String, UnitPoint) -> Void)?
    /// Called on every real offset/content change. This is the cheap
    /// replacement for per-frame SwiftUI geometry preferences: one AppKit
    /// bounds notification, and the view only mutates state when a derived
    /// value (at-bottom flag, current message id) actually changes.
    package var onScroll: ((Snapshot) -> Void)?

    /// Ring buffer of the last clip-view positions. `GET /api/scroll?samples=1`
    /// returns it, which makes a "stopped and then jumped" symptom visible as a
    /// long flat run followed by one large delta.
    private(set) var samples: [ChatScrollSample] = []
    private let sampleLimit = 400
    package var lastCommand: [String: Any]?
    /// Wheel events observed by the app's own local monitor (installed by
    /// ChatPanelView). Lets the diagnostics confirm that a reproduction posted
    /// events that actually reached the app.
    package var wheelEventsObserved = 0
    package var scrollMonitorInstalled = false
    /// Последний жест прокрутки пользователя над лентой (колесо, трекпад,
    /// API-команда). Отличает «пользователь ушёл вверх» от сдвигов
    /// раскладки (C1, 2026-12-12).
    package var lastUserScrollAt: Date?
    /// Идёт live-scroll AppKit (трекпад или перетаскивание ползунка).
    package var isLiveScrolling = false
    /// Вызывается синхронно при изменении высоты документа или вьюпорта:
    /// панель прижимает ленту к низу, пока следование включено (C2).
    package var onGeometryChange: (() -> Void)?
    /// Приёмник AppKit-уведомлений о кадрах и live-scroll (C2).
    package var notificationSink: ChatScrollNotificationSink?
    /// Документ, на кадр которого подписан приёмник.
    package weak var observedDocumentView: NSView?
    /// W1 (2026-12-12): якорь подгрузки старой страницы сверху — высота
    /// документа и offset до вставки. Компенсируется синхронно на смене
    /// кадра документа, до отрисовки (см. ChatScrollBridge+Follow).
    package var prependAnchor: ChatPrependAnchor?
    /// Якорь по строке (как `saveVisible` в Telegram macOS): какая строка
    /// была видна и на какой высоте вьюпорта. Добивает остаток, если прирост
    /// высоты документа включал не только вставку сверху (стрим внизу).
    package var prependRowAnchor: ChatPrependRowAnchor?
    /// Компенсация по высоте уже применена — можно сверять строку.
    package var prependCompensated = false
    var prependOwner: ChatScrollPrependOwner?
    package var userScrollOrigin: Snapshot?
    package var userScrollTowardTail: Bool?
    package var userScrollInputVersion: UInt64 = 0
    /// Native bounds notifications precede the deferred sample. A new SSE
    /// chunk can grow the document between them, moving the bottom.
    package var userScrollArrival: (version: UInt64, offsetY: CGFloat)?
    package var userScrollGeometryChanged = false

    /// - Input: нет.
    /// - Output: нет.
    /// - What: инкрементит счётчик наблюдаемых wheel-событий.
    /// - Dependencies: `wheelEventsObserved`.
    package func noteWheelEvent() {
        wheelEventsObserved += 1
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: помечает, что scroll-монитор установлен.
    /// - Dependencies: `scrollMonitorInstalled`.
    package func noteScrollMonitorInstalled() {
        scrollMonitorInstalled = true
    }

    /// Diagnostic: what view is under the pointer (or under a given screen
    /// point)? Used to find who intercepts scroll-wheel events.
    /// - Input: точка экрана или nil (берётся курсор).
    /// - Output: диагностическая цепочка вью под точкой.
    /// - What: обходит hit-test цепочку и описывает её.
    /// - Dependencies: `NSApp`, `NSEvent.mouseLocation`.
    package func hitChain(atScreenPoint screenPoint: NSPoint? = nil) -> [String: Any] {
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
    /// - Input: вью внутри чата.
    /// - Output: нет.
    /// - What: поднимается до enclosing NSScrollView и биндит его, иначе идёт вручную.
    /// - Dependencies: `bind`, `attachAttempts`.
    package func attach(from view: NSView) {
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

    /// - Input: scroll view.
    /// - Output: нет.
    /// - What: снимает старый observer, сохраняет scrollView и подписывается на bounds.
    /// - Dependencies: `NotificationCenter`, `boundsObserver`.
    private func bind(_ scrollView: NSScrollView) {
        invalidateLegacyPrependIfMappingChanged(for: scrollView)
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
            MainActor.assumeIsolated { self?.captureNativeTailArrival() }
            Task { @MainActor in self?.recordSample() }
        }
        observeFollowSignals(of: scrollView)
        recordSample()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: снимает observer и обнуляет привязки.
    /// - Dependencies: `boundsObserver`, `NotificationCenter`.
    package func detach() {
        if prependOwner != nil { disarmPrependAnchors() }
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
    /// - Input: функция прыжка к якорю.
    /// - Output: нет.
    /// - What: сохраняет прокси ScrollViewReader.
    /// - Dependencies: `anchorJumper`.
    package func registerAnchorJumper(_ jump: @escaping (String, UnitPoint) -> Void) {
        anchorJumper = jump
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: обнуляет прокси.
    /// - Dependencies: `anchorJumper`.
    package func clearAnchorJumper() {
        anchorJumper = nil
    }

    // MARK: - State

    package struct Snapshot {
        package var offsetY: CGFloat
        package var maxOffsetY: CGFloat
        package var viewportHeight: CGFloat
        package var documentHeight: CGFloat
        package var isAtBottom: Bool
        package var isAtTop: Bool

        package static let empty = Snapshot(
            offsetY: 0,
            maxOffsetY: 0,
            viewportHeight: 0,
            documentHeight: 0,
            isAtBottom: true,
            isAtTop: true
        )

        package var json: [String: Any] {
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

    /// - Input: scroll view.
    /// - Output: снимок offset/высот.
    /// - What: считает вьюпорт, высоту документа и maxOffsetY.
    /// - Dependencies: `Snapshot`.
    package func snapshot(for scrollView: NSScrollView) -> Snapshot {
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

    /// - Input: нет.
    /// - Output: снимок привязанного scroll view или пустой.
    /// - What: делегирует перегрузке.
    /// - Dependencies: `scrollView`, `snapshot(for:)`.
    package func snapshot() -> Snapshot {
        guard let scrollView else { return .empty }
        return snapshot(for: scrollView)
    }

    /// Реальный масштаб окна чата, даже когда проба ленты ещё не привязалась.
    package var scrollBackingScale: CGFloat {
        if let scale = scrollView?.window?.backingScaleFactor { return scale }
        return resolvedScrollView()?.window?.backingScaleFactor ?? 1
    }

    /// Текущая позиция скролла (для расчёта видимой строки и компенсации
    /// высоты при подгрузке истории).
    /// - Input: нет.
    /// - Output: актуальная позиция скролла.
    /// - What: использует окно или резолвит scroll view.
    /// - Dependencies: `snapshot(for:)`, `resolvedScrollView`.
    package func currentSnapshot() -> Snapshot {
        if let scrollView, scrollView.window != nil {
            return snapshot(for: scrollView)
        }
        guard let resolved = resolvedScrollView() else { return .empty }
        return snapshot(for: resolved)
    }

    /// Поставить смещение напрямую, без SwiftUI-анимации и без записи в лог.
    /// Используется для компенсации вставки старых сообщений: контент
    /// добавляется сверху, а вьюпорт должен остаться на том же тексте.
    /// - Input: смещение.
    /// - Output: нет.
    /// - What: ставит offset без анимации и лога, предпочитая привязанный view.
    /// - Dependencies: `scrollView`, `resolvedScrollView`.
    package func setOffset(_ offset: CGFloat) {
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
    package func pinToBottom() {
        guard let scrollView = (self.scrollView?.window != nil ? self.scrollView : resolvedScrollView()) else {
            return
        }
        let snap = snapshot(for: scrollView)
        guard !ChatScrollLogic.isAtPhysicalBottom(
            offsetY: snap.offsetY, maxOffsetY: snap.maxOffsetY,
            backingScale: scrollView.window?.backingScaleFactor ?? 1
        ) else { return }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: snap.maxOffsetY))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - Window fallback

    /// When no probe has attached (e.g. the lazy stack has not materialized
    /// the bottom sentinel yet), find the most likely chat scroll view by
    /// scanning the key window's view tree. The chat scroll view is the
    /// largest visible vertical scroll container. This keeps the API usable
    /// in every scroll position — the probe remains the preferred source.
    /// - Input: нет.
    /// - Output: кандидаты-скроллы ключевого окна с площадью и высотой.
    /// - What: обходит дерево вью и собирает вертикальные скроллы.
    /// - Dependencies: `NSApp`, `walk`.
    package func windowScrollViews() -> [(view: NSScrollView, area: CGFloat, documentHeight: CGFloat, frame: CGRect)] {
        // Headless/CLI-контекст (SwiftPM-тесты): `NSApp` там nil, и обращение
        // к IUO роняло бы процесс фатально — API отвечает ошибкой вместо краша.
        guard let app = NSApp,
              let window = app.keyWindow
                ?? app.mainWindow
                ?? app.windows.first(where: { $0.isVisible }) else {
            return []
        }
        var found: [NSScrollView] = []
        /// - Input: вью.
        /// - Output: нет.
        /// - What: рекурсивно добавляет NSScrollView в found.
        /// - Dependencies: `found`.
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

    /// - Input: нет.
    /// - Output: лучший chat scroll view или nil.
    /// - What: предпочитает привязанный широкий, иначе самый крупный из окна.
    /// - Dependencies: `windowScrollViews`.
    package func resolvedScrollView() -> NSScrollView? {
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
    /// - Input: нет.
    /// - Output: нет.
    /// - What: биндит window-скан кандидат, если probe не привязался, и помечает источник.
    /// - Dependencies: `resolvedScrollView`, `bind`, `monitoringSource`.
    package func ensureMonitoring() {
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

    /// - Input: нет.
    /// - Output: нет.
    /// - What: записывает сэмпл offset и переподписывается при смене documentView.
    /// - Dependencies: `scrollView`, `observedDocumentView`.
    package func recordSample() {
        guard let boundScrollView = scrollView else { return }
        invalidateLegacyPrependIfMappingChanged(for: boundScrollView)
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
