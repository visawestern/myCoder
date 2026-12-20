import SwiftUI
import AppKit

extension ChatPanelView {
    /// Прокрутка чата: явные переходы плюс «прилипание» к низу.
    ///
    /// Правило владельца: автопрокрутка включена, пока не видна кнопка
    /// «вниз»; любое движение вверх (колесо мыши или ползунок, хоть на
    /// миллиметр) её выключает; возврат в самый низ включает снова.
    /// Рост контента follow НЕ выключает — иначе кнопка мигала бы
    /// посреди стрима. Поле `isChatBottomVisible` — latch этого правила
    /// (true = follow включён, кнопки нет).

    /// Applies a scroll snapshot to the view state: updates the follow latch
    /// (кнопка «вниз» ⇔ follow выключен) и текущее сообщение навигатора.
    /// Скролл ничего не подгружает и не двигает: тянет только кнопка вниз.
    ///
    /// Позиция скролла приходит одним AppKit-наблюдателем. В состоянии
    /// обновляем только изменившиеся производные значения — иначе каждое
    /// колесо перестраивало бы весь чат (прежние GeometryReader-preferences
    /// делали именно это).
    /// - Input: снимок прокрутки из AppKit-наблюдателя и proxy ленты.
    /// - Output: нет; обновлены высота вьюпорта, latch следования за низом и текущее
    ///   сообщение навигатора, при сползании раскладки лента прижата к низу.
    /// - What: latch гасит только жест пользователя вверх; окно прыжка к низу
    ///   держит его включённым, пока пользователь не крутит сам.
    /// - Dependencies: `ChatScrollLogic.followingTail`, `shouldRepinAfterLayoutDrift`,
    ///   `ChatScrollBridge`, `updateCurrentVisibleUserMessage`, `maybeLoadOlderPage`.
    package func applyScrollSnapshot(_ snapshot: ChatScrollBridge.Snapshot,
                                     proxy: ScrollViewProxy) {
        guard snapshot.viewportHeight > 0 else { return }
        // C4: `@State` пишется только при реальной смене высоты вьюпорта,
        // а не на каждом тике — иначе скролл перерисовывал бы всю панель.
        if abs(snapshot.viewportHeight - chatViewportHeight) > 0.5 {
            chatViewportHeight = snapshot.viewportHeight
        }
        // Latch следования: сдвиг вверх РУКОЙ пользователя (колесо, трекпад,
        // ползунок хоть на миллиметр) выключает follow и показывает кнопку;
        // возврат в самый низ включает снова. Сдвиги раскладки (LazyVStack
        // домерил строки, кламп offset, анимация scrollTo) latch больше не
        // гасят (C1, 2026-12-12).
        let bridge = ChatScrollBridge.shared
        let userScrolling = bridge.isUserScrolling()
        let backingScale = bridge.scrollBackingScale
        let atPhysicalBottom = ChatScrollLogic.isAtPhysicalBottom(
            offsetY: snapshot.offsetY, maxOffsetY: snapshot.maxOffsetY, backingScale: backingScale)
        // S11: сразу после программного ухода от низа (навигатор, фокус)
        // запоздавший снапшот ещё видит старый низ — latch не включаем.
        let suppressed = scrollTracking.isFollowSuppressed()
        // Якорь у низа: при сжатии документа не выше нового дна, иначе
        // кламп раскладки выглядел бы как уход вверх от старого якоря.
        if snapshot.maxOffsetY < scrollTracking.followAnchorOffsetY {
            scrollTracking.followAnchorOffsetY = snapshot.maxOffsetY
        }
        let wasFollowing = isChatBottomVisible && !scrollTracking.releasedByLiveOffset
        let userReturn = bridge.consumeUserScrollOrigin(at: snapshot)
        if userReturn != nil { scrollTracking.releasedByLiveOffset = false }
        let followingByRule = userReturn != nil || ChatScrollLogic.followingTail(
            previousOffsetY: scrollTracking.lastOffsetY,
            currentOffsetY: snapshot.offsetY,
            isAtBottom: atPhysicalBottom,
            wasFollowing: wasFollowing,
            isUserScrolling: !atPhysicalBottom && userScrolling,
            previousMaxOffsetY: scrollTracking.lastMaxOffsetY,
            currentMaxOffsetY: snapshot.maxOffsetY,
            anchorOffsetY: scrollTracking.followAnchorOffsetY,
            backingScale: backingScale)
        // S1c: программный прыжок к низу ещё не устоялся — его собственное
        // settle-уменьшение offset (scrollTo садится на reading-позицию
        // ниже max) не гасит latch; гасит только жест пользователя вверх,
        // который заодно отменяет окно прыжка и отложенные прижатия.
        let jumpActive = scrollTracking.pendingTailJump != nil
        let gestureSinceJump = bridge.lastUserScrollAt != nil || userScrolling
            || scrollTracking.releasedByLiveOffset
        if gestureSinceJump {
            if jumpActive { scrollTracking.pendingTailJump = nil }
            scrollTracking.pendingOpeningTail = nil
        }
        let following = !suppressed
            && (jumpActive && !gestureSinceJump ? true : followingByRule)
        let previousMaxOffsetY = scrollTracking.lastMaxOffsetY
        scrollTracking.lastOffsetY = snapshot.offsetY
        scrollTracking.lastMaxOffsetY = snapshot.maxOffsetY
        // Якорь обновляется только у самого низа: кумулятивный уход вверх
        // от него ловит мелкие шаги трекпада/колеса (owner 15.12).
        if following, atPhysicalBottom || userReturn != nil {
            scrollTracking.followAnchorOffsetY = snapshot.offsetY
        }
        if isChatBottomVisible != following {
            isChatBottomVisible = following
            messageStore.isPinnedToBottom = following
        }
        // Follow включён, а низ уехал не от руки пользователя — вернуть
        // (как в мессенджере: низ ленты стоит на месте, C2). Рост документа
        // (раскрытый спойлер, новые строки) репин не триггерит: чтение
        // не должно прыгать вниз (owner 14.12).
        if following, userReturn != nil, !atPhysicalBottom {
            // The gesture reached the native bottom before the latest chunk.
            // Re-check the live offset in case the reader already moved up.
            pinLiveTail()
        } else if ChatScrollLogic.shouldRepinAfterLayoutDrift(
            isFollowing: following,
            isUserScrolling: userScrolling,
            isAtBottom: atPhysicalBottom,
            previousMaxOffsetY: previousMaxOffsetY,
            currentMaxOffsetY: snapshot.maxOffsetY) {
            followTailOnContentGrowth()
        }
        updateCurrentVisibleUserMessage(snapshot: snapshot)
        // W1 (owner 2026-12-12): лента — окно, старые страницы подгружаются
        // заранее при прокрутке вверх. Вставка сверху больше не уносит
        // вьюпорт: мост компенсирует прирост высоты до отрисовки.
        maybeLoadOlderPage(snapshot: snapshot)
    }

    /// Кнопка «вниз» в правом нижнем углу (вынесена из ChatPanelView.swift
    /// ради лимита 600 строк файла).
    /// - Input: proxy скролла ленты.
    /// - Output: представление кнопки или пусто при включённом follow.
    /// - What: показывает кнопку, пока latch follow выключен; нажатие
    ///   жёстко уводит к самому низу полной истории.
    /// - Dependencies: `activateTailFollow`, `ChatScrollLogic`.
    @ViewBuilder
    package func scrollToBottomOverlay(proxy: ScrollViewProxy, messageCount: Int) -> some View {
        if ChatScrollLogic.showsScrollToBottomButton(
            isBottomVisible: isChatBottomVisible,
            messageCount: messageCount
        ) {
            ScrollToBottomButton {
                // Жёстко вниз (owner 2026-12-12): прошлая позиция забыта —
                // latch и активное сообщение сбрасываются на последнее
                // ДО анимации, и ничто потом не тянет вьюпорт обратно.
                // Без анимации: анимированный scrollTo останавливается у
                // нижней кромки последней строки, выше настоящего низа, и
                // спорил бы с прижатием к низу кадр за кадром (дрожь).
                jumpToTail(proxy: proxy, animated: false)
            }
            .padding(.trailing, 16)
            .padding(.bottom, 12)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .animation(.easeOut(duration: 0.15), value: isChatBottomVisible)
        }
    }

    /// Явный переход к самому низу (кнопка «вниз»): latch и активное
    /// сообщение обновляются СРАЗУ, до анимации, а прошлый offset забыт
    /// (lastScrollOffsetY := текущий), чтобы транзитные снапшоты не
    /// разрешили «текущим» промежуточные сообщения по пути вниз.
    /// - Input: нет.
    /// - Output: нет; latch включён, прошлый offset забыт, активным стало последнее
    ///   сообщение пользователя.
    /// - What: сбрасывает заморозки, жест до нажатия и якоря подгрузки, чтобы ничто
    ///   не вернуло ленту назад.
    /// - Dependencies: `ChatScrollBridge.currentSnapshot`, `disarmPrependAnchors`,
    ///   `messageStore.navigatorIndex`.
    package func activateTailFollow() {
        isChatBottomVisible = true
        messageStore.isPinnedToBottom = true
        let snapshot = ChatScrollBridge.shared.currentSnapshot()
        scrollTracking.lastOffsetY = snapshot.offsetY
        scrollTracking.lastMaxOffsetY = snapshot.maxOffsetY
        scrollTracking.followAnchorOffsetY = ChatScrollLogic.isAtPhysicalBottom(
            offsetY: snapshot.offsetY, maxOffsetY: snapshot.maxOffsetY,
            backingScale: ChatScrollBridge.shared.scrollBackingScale
        ) ? snapshot.offsetY : 0
        scrollTracking.currentMessageFrozenUntil = nil
        scrollTracking.followSuppressedUntil = nil
        scrollTracking.releasedByLiveOffset = false
        // Жест пользователя, начатый до нажатия, больше не считается:
        // иначе инерция трекпада сразу погасила бы только что включённый latch.
        ChatScrollBridge.shared.lastUserScrollAt = nil
        ChatScrollBridge.shared.userScrollOrigin = nil
        // A3: якорь недавней подгрузки не должен тянуть ленту обратно.
        ChatScrollBridge.shared.disarmPrependAnchors()
        let lastUserID = messageStore.navigatorIndex.last?.id
            ?? displayMessages.last(where: { $0.role == .user })?.id
        if let lastUserID { currentUserMessageID = lastUserID }
    }

    /// Переход к самому низу в два этапа (owner 2026-12-12): сначала scrollTo
    /// к якорю у низа, чтобы LazyVStack материализовал хвост, затем повторные
    /// прижатия по ЖИВОЙ высоте документа, пока latch включён. Один scrollTo
    /// по оценённым высотам уезжал в пустую область за ещё не измеренными
    /// строками — экран оставался белым у самого низа.
    ///
    /// - Input: proxy скролла ленты и признак анимации первой фазы.
    /// - Output: нет.
    /// - What: фаза 1 — scrollTo к последней строке; фаза 2 — повторный
    ///   scrollTo к ней же после раскладки (материализация хвоста) и pinToBottom
    ///   по живой высоте документа с клампом перелёта.
    /// - Dependencies: `activateTailFollow`, `ChatScrollBridge.pinToBottom`.
    package func jumpToTail(proxy: ScrollViewProxy, animated: Bool) {
        activateTailFollow()
        // S1c: окно прыжка до последнего отложенного прижатия включительно.
        // Пока оно активно, settle-уменьшение offset после scrollTo не
        // гасит latch (см. applyScrollSnapshot).
        let jump = scrollTracking.beginTailJump()
        let sessionID = messageStore.currentSessionID
        // Фаза 1 — к ПОСЛЕДНЕЙ СТРОКЕ, а не к сентинелу-якорю: по оценкам
        // LazyVStack сентинел уезжал в пустоту за материализованными
        // строками (пустой экран у самого низа). Последняя строка обязана
        // материализоваться с реальной высотой.
        let scrollToTail = {
            if let lastID = displayMessages.last?.id {
                proxy.scrollTo(lastID, anchor: .bottom)
            } else {
                proxy.scrollTo(ChatScrollLogic.bottomAnchorID, anchor: .bottom)
            }
        }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { scrollToTail() }
        } else {
            scrollToTail()
        }
        // Фаза 2. Основную работу делает наблюдатель кадра документа (C2):
        // пока latch включён, каждое домеривание хвоста прижимает ленту к
        // низу в том же проходе раскладки. Повторный `scrollTo` к последней
        // строке (S1, 2026-12-13): после первой прокрутки LazyVStack мог
        // разматериализовать хвост, и высота документа осталась из оценок —
        // одно прижатие по offset ставило вьюпорт в пустоту (белый экран).
        // Повторный id-scrollTo заставляет стек материализовать строку с
        // реальной высотой; прижатие после него клампит возможный перелёт.
        // S1c: пин — отдельным тиком ПОСЛЕ того, как scrollTo применился:
        // немедленный pin в том же тике scrollTo перекрывал вновь, и offset
        // оставался на reading-позиции ниже max, а её settle-уменьшение
        // гасило latch (кнопка возвращалась при видимом хвосте).
        for delay in [0.12, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard canSettleExplicitTailJump(jump, sessionID: sessionID) else {
                    if delay == 0.5 { scrollTracking.finishTailJump(jump) }
                    return
                }
                scrollToTail()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    defer { if delay == 0.5 { scrollTracking.finishTailJump(jump) } }
                    guard canSettleExplicitTailJump(jump, sessionID: sessionID) else { return }
                    let bridge = ChatScrollBridge.shared
                    bridge.pinToBottom()
                    scrollTracking.rememberLiveTail(bridge.currentSnapshot(), backingScale: bridge.scrollBackingScale)
                }
            }
        }
    }

    /// - Input: метка явного перехода к хвосту и его чат.
    /// - Output: true, пока этот переход ещё можно домерить.
    /// - What: любой следующий жест отменяет отложенное прижатие этого
    ///   открытия/клика, даже если окно распознавания жеста уже истекло.
    /// - Dependencies: ChatScrollTracking, ChatScrollBridge.
    private func canSettleExplicitTailJump(_ jump: UUID, sessionID: String?) -> Bool {
        let bridge = ChatScrollBridge.shared
        return scrollTracking.pendingTailJump == jump
            && messageStore.currentSessionID == sessionID
            && !scrollTracking.isFollowSuppressed()
            && !scrollTracking.releasedByLiveOffset
            && bridge.lastUserScrollAt == nil
            && !bridge.isUserScrolling()
    }

    /// Программный уход от низа (навигатор, фокус из уведомления, якорь API).
    ///
    /// - Input: нет.
    /// - Output: нет — latch следования выключен, кнопка «вниз» видна.
    /// - What: такой переход не жест колеса, поэтому сам latch не погасит
    ///   (C1); без явного выключения следующий чанк стрима утянул бы
    ///   читателя обратно вниз (C9).
    /// - Dependencies: `isChatBottomVisible`, `messageStore.isPinnedToBottom`.
    package func releaseTailFollow() {
        // S11: переход ещё не доехал — запоздавший снапшот у старого низа
        // не должен снова включить следование и утащить ленту вниз.
        scrollTracking.followSuppressedUntil = Date().addingTimeInterval(0.8)
        // S1c: уход от низа отменяет и окно прыжка — отложенные прижатия
        // фазы 2 не должны вернуть ленту вниз после навигатора/фокуса.
        scrollTracking.pendingTailJump = nil
        scrollTracking.pendingOpeningTail = nil
        // A3: переход владеет вьюпортом — якорь подгрузки, взведённый до
        // него, больше не возвращает ленту к прежней строке.
        ChatScrollBridge.shared.disarmPrependAnchors()
        if isChatBottomVisible {
            isChatBottomVisible = false
        }
        messageStore.isPinnedToBottom = false
    }

    /// Автопрокрутка за ростом контента (стрим, новые сообщения, смена высоты
    /// строк): работает ТОЛЬКО при включённом latch (кнопки «вниз» нет).
    /// Стоит читателю уйти вверх — latch гаснет в applyScrollSnapshot, и
    /// лента больше не тянется (owner 2026-12-12).
    ///
    /// - Input: нет (latch и снапшот читаются из состояния и моста).
    /// - Output: нет — при включённом latch лента прижимается к низу.
    /// - What: пока кнопки «вниз» нет, вьюпорт следует за новым контентом.
    /// - Dependencies: `ChatScrollLogic.shouldPinToBottom`, `ChatScrollBridge.pinToBottom`.
    package func followTailOnContentGrowth() {
        let bridge = ChatScrollBridge.shared
        guard scrollTracking.pendingOpeningTail == nil, scrollTracking.pendingTailJump == nil,
              !bridge.isUserScrolling(), !scrollTracking.isFollowSuppressed() else { return }
        pinLiveTail()
    }

    /// - Input: current scroll bridge and follow latch.
    /// - Output: none.
    /// - What: checks the clip at the moment of pinning, including delayed arrivals.
    /// - Dependencies: ChatScrollTracking.followLiveTailIfAllowed.
    private func pinLiveTail() {
        let bridge = ChatScrollBridge.shared
        scrollTracking.followLiveTailIfAllowed(
            bridge.currentSnapshot(), wasFollowing: isChatBottomVisible, backingScale: bridge.scrollBackingScale
        ) {
            bridge.pinToBottom()
            return bridge.currentSnapshot()
        }
    }

    /// Кадры пользовательских строк в content-пространстве. Меняются только
    /// при изменении контента.
    ///
    /// - Input: кадры строк из preference; id последней строки ленты (из
    ///   снимка фида того же прохода `body`).
    /// - Output: нет — обновляет `chatRowFrames` и активное сообщение.
    /// - What: C6 (2026-12-12): id берутся из сырой ленты, без повторного
    ///   прогона конвейера отображения (`displayMessages`) на каждый чанк и
    ///   каждую материализацию строки. Отображаемые id — подмножество сырых.
    /// - Dependencies: `ChatNavigatorLayoutLogic.merged`, `followTailOnContentGrowth`.
    package func handleUserRowFrames(_ value: [String: CGRect], latestID: String?) {
        let validIDs = Set(messageStore.messages.map(\.id))
        // Вставка сверху: видимая строка возвращается на свою высоту по
        // свежему замеру (приём Telegram macOS), если прирост высоты
        // включал и рост хвоста.
        _ = ChatScrollBridge.shared.correctPrependRow(frames: value)

        // Без пагинации (owner 2026-12-12) строки никогда не вставляются над
        // вьюпортом и не урезаются, поэтому сдвигов кадров от prepend нет:
        // только текущий замер поверх запомненных позиций.
        // Merge, never replace: LazyVStack stops reporting off-screen rows and
        // the navigator must still know where they are.
        let merged = ChatNavigatorLayoutLogic.merged(
            stored: chatRowFrames,
            reported: value,
            validIDs: validIDs
        )
        if merged != chatRowFrames {
            chatRowFrames = merged
        }

        // Замер последней строки нужен только навигатору (кадры строк).
        // Прокрутка считает цель по ЖИВОЙ высоте документа: этот замер
        // устаревает, когда LazyVStack разматериаловывает дальние строки, и
        // тогда `latestContentBottom` указывает на старое сообщение — чат
        // считал читателя «прижатым» у него и стягивал обратно вниз (owner
        // report 2026-12-03: колесом вверх не уйти ни на пиксель).
        // Замер последней строки нужен только навигатору (кадры строк). Рост
        // контента двигает скролл только при включённом follow — кнопка
        // «вниз» скрыта (правило владельца, см. заголовок файла).
        if let latestID, let frame = value[latestID],
           latestContentBottom != frame.maxY {
            latestContentBottom = frame.maxY
        }
        followTailOnContentGrowth()
        updateCurrentVisibleUserMessage()
    }

    /// Watches the user's wheel and scroll-key scrolling in this window: counts events for
    /// the diagnostics API (`wheelEventsObserved`) and marks a user gesture
    /// when the pointer is over the feed. Only a user gesture may turn the
    /// tail-follow latch off (C1, 2026-12-12); layout shifts no longer do.
    /// - Input: нет.
    /// - Output: нет; установлен локальный монитор колеса и клавиш прокрутки (повторно
    ///   не ставится).
    /// - What: отмечает жест пользователя над лентой и просит старую страницу в
    ///   короткой ленте.
    /// - Dependencies: `NSEvent.addLocalMonitorForEvents`, `ChatScrollBridge.noteWheelEvent`,
    ///   `noteKeyEvent`, `loadOlderOnWheelIfNeeded`.
    package func installScrollWheelMonitor() {
        guard scrollEventMonitor == nil else { return }
        scrollEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { event in
            // Клавиши прокрутки (PageUp/Down, стрелки, Home/End, пробел) в
            // ленте — тоже жест пользователя: без этого во время стрима
            // лента тянулась вниз, как будто прокрутки не было (2026-12-12).
            if event.type == .keyDown {
                ChatScrollBridge.shared.noteKeyEvent(event)
                return event
            }
            // Счётчик диагностики + отметка жеста пользователя над лентой:
            // только такой сдвиг вверх выключает следование за низом (C1).
            ChatScrollBridge.shared.noteWheelEvent(event)
            // W1: короткая лента не скроллится — жест вверх сам просит
            // старую страницу.
            loadOlderOnWheelIfNeeded(event)
            return event
        }
        ChatScrollBridge.shared.noteScrollMonitorInstalled()
    }

    /// - Input: нет.
    /// - Output: нет; монитор снят и забыт.
    /// - What: парный вызов к установке, при закрытии панели.
    /// - Dependencies: `NSEvent.removeMonitor`.
    package func removeScrollWheelMonitor() {
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        scrollEventMonitor = nil
    }

    /// Keeps the visible message and the persisted draft in sync with the
    /// session the chat is now showing.
    /// - Input: id сессии, которую теперь показывает чат, и proxy ленты.
    /// - Output: нет; состояние прокрутки прошлого чата сброшено, лента уходит к низу,
    ///   загружен черновик новой сессии.
    /// - What: срабатывает только при реальной смене сессии; спойлеры и кадры строк
    ///   прошлого чата не переносятся.
    /// - Dependencies: `ChatScrollLogic.shouldScrollOnSessionChange`, `ChatSpoilerStore`,
    ///   `jumpToTail`, `loadDraft`.
    package func handleSessionChange(_ newID: String?, proxy: ScrollViewProxy) {
        guard ChatScrollLogic.shouldScrollOnSessionChange(
            oldSessionID: scrolledSessionID,
            newSessionID: newID
        ) else { return }
        scrolledSessionID = newID
        ChatScrollBridge.shared.disarmPrependAnchors()
        // Вход в чат — все спойлеры закрыты (owner report 2026-12-06):
        // выбор предыдущего чата не протекает в новый.
        appState.environment.spoilers.reset()
        // Frames belong to the previous chat's content. Keeping them would
        // resolve a highlight against the wrong rows for one layout pass.
        chatRowFrames = [:]
        // Замеры низа/диапазона тоже относятся к прошлому чату: со старым
        // latestContentBottom первый снапшот новой сессии считал pin по чужой
        // геометрии и мог прокрутить ленту в случайное место.
        latestContentBottom = 0
        // Scroll-latch прошлого чата (F-MV-1): новый чат открывается у низа,
        // а прошлый offset принадлежал чужой геометрии.
        scrollTracking.lastOffsetY = 0
        scrollTracking.lastMaxOffsetY = 0
        scrollTracking.followAnchorOffsetY = 0
        scrollTracking.pendingTailJump = nil
        scrollTracking.releasedByLiveOffset = false
        scrollTracking.currentMessageFrozenUntil = nil
        isChatBottomVisible = true
        currentUserMessageID = nil
        stageInitialTailPlacement(proxy: proxy)
        loadDraft(for: newID)
    }

    /// - Input: proxy ленты.
    /// - Output: нет; при первом показе сессии лента уходит к низу.
    /// - What: тот же переход, что при смене сессии, без сброса состояния.
    /// - Dependencies: `ChatScrollLogic.shouldScrollOnSessionChange`, `jumpToTail`.
    package func scrollToBottomOnAppear(proxy: ScrollViewProxy) {
        guard ChatScrollLogic.shouldScrollOnSessionChange(
            oldSessionID: scrolledSessionID,
            newSessionID: messageStore.currentSessionID
        ) else { return }
        scrolledSessionID = messageStore.currentSessionID
        stageInitialTailPlacement(proxy: proxy)
    }

    /// - Input: прокси открытой ленты.
    /// - Output: нет; у первой истории есть одна отменяемая попытка встать внизу.
    /// - What: не относит жест и замеры из закрытого чата к новому открытию.
    /// - Dependencies: `scrollTracking`, `positionFirstHistoryAtTail`.
    private func stageInitialTailPlacement(proxy: ScrollViewProxy) {
        scrollTracking.pendingOpeningTail = UUID()
        ChatScrollBridge.shared.lastUserScrollAt = nil
        ChatScrollBridge.shared.userScrollOrigin = nil
        positionFirstHistoryAtTail(proxy: proxy)
    }

    /// - Input: прокси ленты открытого чата.
    /// - Output: нет; одна постановка внизу после появления первых строк.
    /// - What: допускает первый локальный хвост без ожидания фоновой сети.
    /// - Dependencies: `scrollTracking`, `messageStore`, `jumpToTail`.
    package func positionFirstHistoryAtTail(proxy: ScrollViewProxy) {
        guard let ticket = scrollTracking.pendingOpeningTail,
              let sessionID = messageStore.currentSessionID, scrolledSessionID == sessionID,
              !messageStore.messages.isEmpty || messageStore.loadedSessionID == sessionID else { return }
        DispatchQueue.main.async {
            guard scrollTracking.pendingOpeningTail == ticket else { return }
            scrollTracking.pendingOpeningTail = nil
            let bridge = ChatScrollBridge.shared
            guard messageStore.currentSessionID == sessionID, scrolledSessionID == sessionID,
                  !scrollTracking.isFollowSuppressed(), !scrollTracking.releasedByLiveOffset,
                  bridge.lastUserScrollAt == nil, !bridge.isUserScrolling() else { return }
            jumpToTail(proxy: proxy, animated: false)
        }
    }


    // MARK: - Notification focus (open the exact tool-call message)

    /// Applies a pending "show this message" request once its chat is loaded.
    /// The target may sit before the loaded tail; in that case older pages are
    /// fetched first instead of silently doing nothing.
    /// - Input: proxy ленты.
    /// - Output: нет; запрос фокуса выполнен, отложен до догрузки страниц или снят с
    ///   сообщением, что вызова в истории нет.
    /// - What: ждёт загрузки нужного чата; цель вне ленты догружается.
    /// - Dependencies: `MessageFocusLogic`, `revealFocusedMessage`, `loadOlderPagesForFocus`.
    package func applyPendingMessageFocus(proxy: ScrollViewProxy) {
        guard let request = appState.messageFocusRequest else { return }
        guard MessageFocusLogic.applies(request, to: messageStore.currentSessionID) else { return }
        guard !messageStore.isLoadingMessages else { return }

        if MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) {
            revealFocusedMessage(request, proxy: proxy)
            return
        }
        guard messageStore.hasMoreMessages else {
            appState.clearMessageFocus(id: request.id)
            appState.shellActionNotice = "This tool call is no longer in the chat history."
            appState.shellActionNoticeTone = .error
            return
        }
        loadOlderPagesForFocus(request, proxy: proxy)
    }

    /// - Input: запрос фокуса и proxy ленты.
    /// - Output: нет; запрос снят, следование за низом выключено, сообщение
    ///   подсвечено на 2,6 с и прокручено в центр.
    /// - What: прокрутка повторяется трижды, пока LazyVStack раскладывает строку.
    /// - Dependencies: `releaseTailFollow`, `MessageFocusLogic.isLoaded`.
    package func revealFocusedMessage(_ request: MessageFocusRequest, proxy: ScrollViewProxy) {
        appState.clearMessageFocus(id: request.id)
        releaseTailFollow()
        highlightedMessageID = request.messageID
        highlightClearTask?.cancel()
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            if highlightedMessageID == request.messageID {
                highlightedMessageID = nil
            }
        }
        // LazyVStack needs a beat to lay the target row out; retry a few
        // times instead of scrolling once into an empty slot.
        for delay in [0.05, 0.25, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard messageStore.currentSessionID == request.sessionID,
                      MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) else {
                    return
                }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(request.messageID, anchor: .center)
                }
            }
        }
    }

    /// Фокус на сообщение, которого нет в ленте: лента — окно (W1), поэтому
    /// она догружается страницами до цели; не нашлось — честный отказ.
    /// - Input: запрос фокуса и proxy ленты.
    /// - Output: нет; запущена одна задача догрузки до цели, затем показ или отказ.
    /// - What: второй запрос, пока идёт догрузка, игнорируется.
    /// - Dependencies: `seekMessage`, `MessageFocusLogic`, `revealFocusedMessage`.
    package func loadOlderPagesForFocus(_ request: MessageFocusRequest, proxy: ScrollViewProxy) {
        guard focusLoadingTask == nil else { return }
        // S11: подгрузка до цели — уже уход от низа; стрим не тянет вниз.
        releaseTailFollow()
        focusLoadingTask = Task { @MainActor in
            defer { focusLoadingTask = nil }
            guard let sessionID = messageStore.currentSessionID else { return }
            _ = await seekMessage(request.messageID, sessionID: sessionID)
            guard messageStore.currentSessionID == sessionID else { return }
            guard MessageFocusLogic.applies(request, to: messageStore.currentSessionID),
                  MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) else {
                appState.clearMessageFocus(id: request.id)
                appState.shellActionNotice = "This tool call is no longer in the chat history."
                appState.shellActionNoticeTone = .error
                return
            }
            revealFocusedMessage(request, proxy: proxy)
        }
    }
}
