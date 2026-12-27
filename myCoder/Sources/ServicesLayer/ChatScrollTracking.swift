import Foundation

/// Изменяемое состояние скролла, которое НЕ должно перерисовывать панель
/// чата (C4, 2026-12-12). Раньше `lastScrollOffsetY` был `@State` и
/// писался на каждом тике скролла. Класс в `@State` создаётся один раз на
/// панель, а запись его полей SwiftUI не отслеживает.
package final class ChatScrollTracking {

    package init() {}
    /// Offset прошлого снапшота: по направлению сдвига считается latch.
    package var lastOffsetY: CGFloat = 0
    /// Якорь у низа: offset в последний момент, когда лента была у самого
    /// низа. Кумулятивный уход вверх от якоря (>0.5pt) гасит follow даже
    /// если каждый шаг трекпада/колеса мельче порога шага (owner 15.12).
    /// При сжатии документа якорь клампится к новому низу во вью.
    package var followAnchorOffsetY: CGFloat = 0
    /// До этого момента активное сообщение навигатора не пересчитывается:
    /// идёт программный переход, промежуточные строки не должны мигать.
    package var currentMessageFrozenUntil: Date?
    /// Максимальный offset прошлого снапшота: сжатие документа отличает
    /// кламп раскладки от настоящего сдвига вверх (S11).
    package var lastMaxOffsetY: CGFloat = 0
    /// S11: после программного ухода от низа (навигатор, фокус, якорь) до
    /// этого момента latch не включается и лента не тянется вниз — даже
    /// если запоздавший снапшот ещё видит старый низ.
    package var followSuppressedUntil: Date?

    /// Явное открытие/клик «вниз» до последнего шага раскладки или отмены.
    package var pendingTailJump: UUID?
    /// Открытие ещё ждёт первую опубликованную историю именно этого чата.
    package var pendingOpeningTail: UUID?
    /// Живой клип уже ушёл от нижней точки, а SwiftUI ещё не принял уведомление.
    package var releasedByLiveOffset = false

    package struct ReadingDocument: Equatable, Sendable {
        let binding: UUID
        let document: ObjectIdentifier

        package init(binding: UUID, document: ObjectIdentifier) {
            self.binding = binding
            self.document = document
        }
    }

    package struct ReadingContext: Equatable, Sendable {
        let visit: UUID
        let selection: UInt64
        let workspace: UUID
        let projectOwner: UUID
        let chatOwner: UInt64
        let inputVersion: UInt64
        package let document: ReadingDocument?

        package init(visit: UUID, selection: UInt64, workspace: UUID,
                     projectOwner: UUID, chatOwner: UInt64, inputVersion: UInt64, document: ReadingDocument?) {
            self.visit = visit
            self.selection = selection
            self.workspace = workspace
            self.projectOwner = projectOwner
            self.chatOwner = chatOwner
            self.inputVersion = inputVersion
            self.document = document
        }
    }

    package struct ReadingJump: Equatable, Sendable {
        fileprivate let mount: UUID
        fileprivate let id: UUID
        fileprivate let context: ReadingContext
    }

    package struct FocusRead: Equatable, Sendable {
        package let request: UUID
        package let jump: ReadingJump
        fileprivate let id: UUID
    }

    package struct FocusReveal: Equatable, Sendable {
        package let request: UUID
        package let jump: ReadingJump
        package let id: UUID
    }

    package struct FocusRevealFrame: Equatable, Sendable {
        package let rect: CGRect
        package let measurement: UUID
        package let sourceRevision: UUID
        package let documentSize: CGSize
        package let viewportSize: CGSize

        package init(rect: CGRect, measurement: UUID, sourceRevision: UUID,
                     documentSize: CGSize, viewportSize: CGSize) {
            self.rect = rect
            self.measurement = measurement
            self.sourceRevision = sourceRevision
            self.documentSize = documentSize
            self.viewportSize = viewportSize
        }
    }

    package private(set) var focusReveal: FocusReveal?
    package private(set) var focusRevealFrame: FocusRevealFrame?

    /// - Input: the exact focus request and guarded reading jump.
    /// - Output: an exclusive landing receipt, initially without geometry.
    /// - What: an issued proxy jump is not proof that its target row landed.
    /// - Dependencies: the already admitted owner and reading context.
    package func beginFocusReveal(request: UUID, jump: ReadingJump) -> FocusReveal {
        let reveal = FocusReveal(request: request, jump: jump, id: UUID())
        focusReveal = reveal
        focusRevealFrame = nil
        return reveal
    }

    /// - Input: the currently reported target frame for one exact landing.
    /// - Output: only that reveal's fresh geometry (or nil if removed).
    /// - What: never reuse geometry from a previous request or mounting.
    /// - Dependencies: current reveal nonce, checked by its owning panel.
    package func reportFocusRevealFrame(_ frame: FocusRevealFrame?, reveal: FocusReveal) {
        guard focusReveal == reveal else { return }
        focusRevealFrame = frame
    }

    package private(set) var readingMount: UUID?
    private var readingDocument: ReadingDocument?
    private var readingJumpID: UUID?
    package private(set) var focusRead: FocusRead?
    private var focusIntent: (request: UUID, context: ReadingContext)?

    /// - Input: a focus request at its first exact mounted native admission.
    /// - Output: true only for the unchanged arrival input/owner, or a fresh user request.
    /// - What: waiting behind an in-flight loader cannot move the same request to a later gesture.
    /// - Dependencies: the initial mounted reading context.
    package func admitFocusIntent(_ request: UUID, context: ReadingContext) -> Bool {
        guard isReadingDocumentReady(context.document) else { return false }
        if let focusIntent, focusIntent.request == request { return focusIntent.context == context }
        focusIntent = (request, context)
        return true
    }

    /// - Input: exact pending request, optionally with the current owner/input.
    /// - Output: whether it is the intent tracked by this reader.
    /// - What: do not let an older action clear or refresh a newer pending request.
    /// - Dependencies: request token and original context.
    package func hasFocusIntent(_ request: UUID, context: ReadingContext? = nil) -> Bool {
        guard let focusIntent, focusIntent.request == request else { return false }
        return context.map { $0 == focusIntent.context } ?? true
    }

    /// - Input: exact consumed, canceled or invalid focus token.
    /// - Output: only that owner's recorded context retired.
    /// - What: late work cannot remove a successor.
    /// - Dependencies: current focus intent identity.
    package func retireFocusIntent(_ request: UUID) {
        if focusIntent?.request == request { focusIntent = nil }
        if focusReveal?.request == request {
            focusReveal = nil
            focusRevealFrame = nil
        }
    }

    /// - Input: a positive attached snapshot from the actual reader.
    /// - Output: true only on its first document/binding edge.
    /// - What: pending focus waits for native input counters to finish binding.
    /// - Dependencies: exact lifecycle mount and native probe.
    package func observeReadingDocument(_ document: ReadingDocument, mount: UUID) -> Bool {
        guard readingMount == mount, readingDocument != document else { return false }
        readingDocument = document
        return true
    }

    /// - Input: current native document read from the owned active bridge.
    /// - Output: readiness only after the first positive callback for that binding.
    /// - What: do not consume a focus request while waiting for initial layout.
    /// - Dependencies: observed exact document.
    package func isReadingDocumentReady(_ document: ReadingDocument?) -> Bool {
        guard let document else { return false }
        return readingDocument == document
    }

    /// - Input: the new ordinary ScrollViewReader token.
    /// - Output: fresh ownership, without changing the scroll offset.
    /// - What: a replacement retires previous retries; body reevaluation does not.
    /// - Dependencies: ChatScrollPresentationMount.
    package func enterReadingMount(_ mount: UUID) {
        guard readingMount != mount else { return }
        readingMount = mount
        readingDocument = nil
        cancelReadingJump()
    }

    /// - Input: the exact departing ScrollViewReader token.
    /// - Output: only that reader's outstanding navigation is retired.
    /// - What: teardown from a retired view cannot invalidate its replacement.
    /// - Dependencies: the current mount identity.
    package func leaveReadingMount(_ mount: UUID) {
        guard readingMount == mount else { return }
        readingMount = nil
        readingDocument = nil
        cancelReadingJump()
    }

    /// - Input: current visit and input receipts at explicit navigation.
    /// - Output: an exclusive retry ticket, or nil before native readiness.
    /// - What: a second jump authorizes only its own deferred scroll.
    /// - Dependencies: current active mount/document.
    package func beginReadingJump(context: ReadingContext) -> ReadingJump? {
        guard let mount = readingMount, let document = context.document, document == readingDocument else { return nil }
        let id = UUID()
        readingJumpID = id
        return ReadingJump(mount: mount, id: id, context: context)
    }

    /// - Input: deferred attempt and current exact owner/input.
    /// - Output: whether the same intent can still move this native reader.
    /// - What: no stale retries across gesture, supersession, remount or same-chat return.
    /// - Dependencies: current mount, source, visit and input receipts.
    package func ownsReadingJump(_ jump: ReadingJump, context: ReadingContext) -> Bool {
        readingJumpID == jump.id && jump.context == context && ownsReadingVisit(jump, context: context)
    }

    /// - Input: retiring focus attempt and current owner.
    /// - Output: same native reader and visit, regardless of newer input.
    /// - What: only this still-mounted reader can reconsider a later request.
    /// - Dependencies: backend project/chat epochs plus native document.
    package func ownsReadingVisit(_ jump: ReadingJump, context: ReadingContext) -> Bool {
        readingMount == jump.mount && context.document != nil && context.document == readingDocument
            && jump.context.document == context.document && jump.context.visit == context.visit
            && jump.context.selection == context.selection && jump.context.workspace == context.workspace
            && jump.context.projectOwner == context.projectOwner && jump.context.chatOwner == context.chatOwner
    }

    /// - Input: exact focus request and its admitted reader.
    /// - Output: ownership token for its potentially asynchronous seek.
    /// - What: a retired task cannot clear or restart its successor.
    /// - Dependencies: current reading jump.
    package func beginFocusRead(request: UUID, jump: ReadingJump) -> FocusRead {
        let read = FocusRead(request: request, jump: jump, id: UUID())
        focusRead = read
        return read
    }

    /// - Input: the particular finished or canceled read.
    /// - Output: true only when clearing current task ownership.
    /// - What: ignore a late defer from an older request/read.
    /// - Dependencies: immutable operation nonce.
    package func finishFocusRead(_ read: FocusRead) -> Bool {
        guard focusRead == read else { return false }
        focusRead = nil
        return true
    }

    /// - Input: none. - Output: no pending explicit reading jump.
    /// - What: retire retries on a competing local action.
    /// - Dependencies: panel-local tracking state.
    package func cancelReadingJump() { readingJumpID = nil }

    /// - Input: explicit away-from-tail transition, optionally keeping its reading jump.
    /// - Output: tail retries canceled, follow suppressed during navigation.
    /// - What: stale geometry cannot re-enable follow before the requested jump.
    /// - Dependencies: the original timed follow latch and reading retry ownership.
    package func suppressTailForReading(now: Date = Date(), invalidatingReadingJump: Bool = true) {
        if invalidatingReadingJump { cancelReadingJump() }
        followSuppressedUntil = now.addingTimeInterval(0.8)
        pendingTailJump = nil
        pendingOpeningTail = nil
    }

    /// - Input: нет.
    /// - Output: метка текущего явного перехода.
    /// - What: новый переход отменяет отложенные шаги предыдущего.
    /// - Dependencies: `pendingTailJump`.
    package func beginTailJump() -> UUID {
        let ticket = UUID()
        pendingTailJump = ticket
        return ticket
    }

    /// - Input: момент проверки.
    /// - Output: true, пока идёт программный уход от низа.
    /// - What: сравнивает с `followSuppressedUntil`.
    /// - Dependencies: нет.
    package func isFollowSuppressed(now: Date = Date()) -> Bool {
        guard let until = followSuppressedUntil else { return false }
        return now < until
    }

    /// - Input: живой снимок, состояние следования, масштаб и действие прижатия.
    /// - Output: нет; безопасное действие выполняется не более одного раза.
    /// - What: все автоматические прижатия проверяются по позиции до роста.
    /// - Dependencies: `ChatScrollLogic`, `rememberLiveTail`.
    package func followLiveTailIfAllowed(
        _ snapshot: ChatScrollBridge.Snapshot, wasFollowing: Bool, backingScale: CGFloat,
        pin: () -> ChatScrollBridge.Snapshot
    ) {
        guard !releasedByLiveOffset, ChatScrollLogic.shouldPinToBottom(
            isFollowing: wasFollowing, offsetY: snapshot.offsetY,
            maxOffsetY: snapshot.maxOffsetY, backingScale: backingScale
        ) else { return }
        // Правило владельца: один физический пиксель вверх отключает
        // автопрокрутку во время стрима. Новый чанк тянет дальше только
        // клип, стоявший у реального низа ДО роста документа. Снимок
        // проверяется до отложенного уведомления AppKit, в масштабе окна
        // (включая Retina). Явное открытие/клик «вниз» обслуживаются отдельно.
        guard ChatScrollLogic.followingTail(
            previousOffsetY: lastOffsetY, currentOffsetY: snapshot.offsetY,
            isAtBottom: false, wasFollowing: wasFollowing, isUserScrolling: false,
            previousMaxOffsetY: lastMaxOffsetY, currentMaxOffsetY: snapshot.maxOffsetY,
            anchorOffsetY: followAnchorOffsetY, backingScale: backingScale
        ) else {
            releasedByLiveOffset = true
            return
        }
        rememberLiveTail(pin(), backingScale: backingScale)
    }

    /// - Input: живой снимок после прижатия и масштаб окна.
    /// - Output: нет; подтверждённый низ записан до следующего уведомления.
    /// - What: следующий чанк не сравнивает клип с низом позапрошлого чанка.
    /// - Dependencies: `ChatScrollLogic.isAtPhysicalBottom`.
    package func rememberLiveTail(_ landed: ChatScrollBridge.Snapshot, backingScale: CGFloat) {
        guard landed.viewportHeight > 0, ChatScrollLogic.isAtPhysicalBottom(
            offsetY: landed.offsetY, maxOffsetY: landed.maxOffsetY, backingScale: backingScale
        ) else { return }
        lastOffsetY = landed.offsetY
        lastMaxOffsetY = landed.maxOffsetY
        followAnchorOffsetY = landed.offsetY
    }

    /// - Input: метка выполненного перехода.
    /// - Output: нет.
    /// - What: завершает только свой переход, не отменяя более новый.
    /// - Dependencies: `pendingTailJump`.
    package func finishTailJump(_ ticket: UUID) {
        if pendingTailJump == ticket { pendingTailJump = nil }
    }

    /// - Input: момент проверки.
    /// - Output: true, пока идёт программный переход навигатора.
    /// - What: сравнивает с `currentMessageFrozenUntil`.
    /// - Dependencies: нет.
    package func isCurrentMessageFrozen(now: Date = Date()) -> Bool {
        guard let until = currentMessageFrozenUntil else { return false }
        return now < until
    }
}
