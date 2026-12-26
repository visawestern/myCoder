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
    /// Общий экземпляр процесса только для диагностики без привязки к окну.
    /// Обычный чат и API с оконным маршрутом используют мост своего владельца.
    package static let shared = ChatScrollBridge()
    let passiveSceneID: UUID?

    /// - Input: none.
    /// - Output: one unbound bridge for an ordinary workspace.
    /// - What: keep scroll samples, anchors and native callbacks local to its window.
    /// - Dependencies: ChatScrollPresentationBindings.
    static func workspace() -> ChatScrollBridge { ChatScrollBridge() }

    /// - Input: a local AppKit event.
    /// - Output: whether this bridge owns the window of that event.
    /// - What: reject the same event in other windows' local monitors.
    /// - Dependencies: scrollView.
    package func ownsWindow(of event: NSEvent) -> Bool {
        guard let window = scrollView?.window else { return false }
        return event.window === window
    }

    private init(passiveSceneID: UUID? = nil) {
        self.passiveSceneID = passiveSceneID
        presentationBindings = ChatScrollPresentationBindings(sceneID: passiveSceneID)
    }

    /// - Input: the exact immutable owner of a local presented scene.
    /// - Output: a private passive bridge, not a process diagnostic route.
    /// - What: starts unbound with no native-window fallback.
    /// - Dependencies: existing native lease state and scene identity.
    static func makePassivePresentationBridge(sceneID: UUID) -> ChatScrollBridge {
        ChatScrollBridge(passiveSceneID: sceneID)
    }

    /// The passive instance accepts only its live native lease. The shared
    /// diagnostic instance retains its original bound-view behavior.
    var passiveBoundScrollView: NSScrollView? {
        guard let scrollView else { return nil }
        if passiveSceneID != nil && !presentationBindings.owns(scrollView) { return nil }
        return scrollView
    }

    private(set) weak var scrollView: NSScrollView?
    private(set) var attachedAt: Date?
    private(set) var attachAttempts = 0
    package var monitoringSource: String?
    private var boundsObserver: NSObjectProtocol?
    let presentationBindings: ChatScrollPresentationBindings
    var bindingEpoch = UUID()
    var followSignalEpoch = UUID()
    private var boundClipIdentity: ObjectIdentifier?
    var legacyAnchorJumper: ((String, UnitPoint) -> Void)?
    /// Called on every real offset/content change. This is the cheap
    /// replacement for per-frame SwiftUI geometry preferences: one AppKit
    /// bounds notification, and the view only mutates state when a derived
    /// value (at-bottom flag, current message id) actually changes.
    var legacyOnScroll: ((Snapshot) -> Void)?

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
    var legacyOnGeometryChange: (() -> Void)?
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
        guard passiveSceneID == nil || passiveBoundScrollView != nil else { return }
        wheelEventsObserved += 1
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: помечает, что scroll-монитор установлен.
    /// - Dependencies: `scrollMonitorInstalled`.
    package func noteScrollMonitorInstalled() {
        scrollMonitorInstalled = true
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
        // A local presentation can attach only with its existing exact probe lease.
        guard passiveSceneID == nil else { return }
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

    /// - Input: existing native scroll view and optional new owned presentation.
    /// - Output: the same diagnostic binding with exact observer generation.
    /// - What: a queued callback from a previous native binding cannot notify its peer.
    /// - Dependencies: NotificationCenter, boundsObserver, exact native mapping.
    func bind(_ scrollView: NSScrollView, notifyOwnedInitial: Bool = false) {
        guard passiveSceneID == nil || presentationBindings.owns(scrollView) else { return }
        invalidateLegacyPrependIfMappingChanged(for: scrollView)
        let clipIdentity = ObjectIdentifier(scrollView.contentView)
        // A new probe lease on the same physical scroll must invalidate old
        // queued callbacks as well; ordinary updates keep the existing epoch.
        if self.scrollView === scrollView, boundClipIdentity == clipIdentity, !notifyOwnedInitial { return }
        if passiveSceneID != nil {
            // A new native reader lease must not inherit another visit's gesture,
            // compensation, or diagnostic sample ring.
            lastUserScrollAt = nil
            disarmPrependAnchors()
            samples.removeAll()
        }
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
        bindingEpoch = UUID()
        let observedBinding = bindingEpoch
        let scrollIdentity = ObjectIdentifier(scrollView)
        boundClipIdentity = clipIdentity
        self.scrollView = scrollView
        monitoringSource = "probe"
        attachedAt = Date()
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isCurrentNativeBinding(epoch: observedBinding,
                    scroll: scrollIdentity, clip: clipIdentity) else { return }
                self.captureNativeTailArrival()
            }
            Task { @MainActor [weak self] in
                guard let self, self.isCurrentNativeBinding(epoch: observedBinding,
                    scroll: scrollIdentity, clip: clipIdentity) else { return }
                self.recordSample()
            }
        }
        observeFollowSignals(of: scrollView)
        recordSample(notifyEvenIfUnchanged: presentationBindings.callbacks(for: scrollView) != nil)
    }

    /// - Input: exact captured native observer generation and scroll/clip identity.
    /// - Output: whether the callback still belongs to the actual bound native scroll.
    /// - What: delayed notifications may not publish into a newly bound window.
    /// - Dependencies: current weak native scroll and binding epoch.
    func isCurrentNativeBinding(epoch: UUID, scroll: ObjectIdentifier, clip: ObjectIdentifier) -> Bool {
        guard epoch == bindingEpoch, let current = passiveBoundScrollView else { return false }
        return ObjectIdentifier(current) == scroll && ObjectIdentifier(current.contentView) == clip
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: снимает observer и обнуляет привязки.
    /// - Dependencies: `boundsObserver`, `NotificationCenter`.
    package func detach() {
        // Ordinary probes have their exact teardown; unowned legacy cleanup
        // must not detach another still-live native presentation.
        guard !presentationBindings.owns(scrollView) else { return }
        detachBoundScroll()
    }

    /// - Input: none; established exact native binding release.
    /// - Output: no retained observer or native binding.
    /// - What: invalidates queued callbacks before the original detach cleanup.
    /// - Dependencies: exact binding epoch and existing stock detach behavior.
    func detachBoundScroll() {
        bindingEpoch = UUID()
        boundClipIdentity = nil
        if prependOwner != nil || passiveSceneID != nil { disarmPrependAnchors() }
        if passiveSceneID != nil { lastUserScrollAt = nil }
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
        guard passiveSceneID == nil || passiveBoundScrollView === scrollView else { return .empty }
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
        guard let scrollView = passiveBoundScrollView else { return .empty }
        return snapshot(for: scrollView)
    }

    /// Реальный масштаб окна чата, даже когда проба ленты ещё не привязалась.
    package var scrollBackingScale: CGFloat {
        if let scale = passiveBoundScrollView?.window?.backingScaleFactor { return scale }
        return resolvedScrollView()?.window?.backingScaleFactor ?? 1
    }

    /// Текущая позиция скролла (для расчёта видимой строки и компенсации
    /// высоты при подгрузке истории).
    /// - Input: нет.
    /// - Output: актуальная позиция скролла.
    /// - What: использует окно или резолвит scroll view.
    /// - Dependencies: `snapshot(for:)`, `resolvedScrollView`.
    package func currentSnapshot() -> Snapshot {
        if let scrollView = passiveBoundScrollView, scrollView.window != nil {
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
        guard let scrollView = (passiveBoundScrollView?.window != nil ? passiveBoundScrollView : resolvedScrollView()) else {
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
        guard let scrollView = (passiveBoundScrollView?.window != nil ? passiveBoundScrollView : resolvedScrollView()) else {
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

    /// - Input: whether a newly bound owned presentation needs its initial sample.
    /// - Output: none.
    /// - What: keeps the same sample ring and document observation; initial delivery is exact to the new owner.
    /// - Dependencies: scrollView and observedDocumentView.
    package func recordSample(notifyEvenIfUnchanged: Bool = false) {
        guard let boundScrollView = passiveBoundScrollView else { return }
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
            if notifyEvenIfUnchanged { onScroll?(current) }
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
