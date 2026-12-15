import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Состояние спойлеров чата (owner report 2026-12-06): выбор пользователя
/// запоминается на визит в чат и перекрывает автоматику стрима; после
/// перезапуска/входа в чат спойлеры снова закрыты (память, не UserDefaults).
@MainActor
@Suite("ChatSpoilerState — состояние спойлеров чата")
struct ChatSpoilerStateLogicTests {

    @Test("Нетронутый спойлер: активный стрим → раскрыт, история → закрыт")
    func untouchedFollowsActiveDefault() {
        #expect(ChatSpoilerStateLogic.isExpanded(userValue: nil, isActiveDefault: true))
        #expect(!ChatSpoilerStateLogic.isExpanded(userValue: nil, isActiveDefault: false))
    }

    @Test("Пользователь закрыл при активном стриме → остаётся закрыт")
    func userCollapsedOverridesActive() {
        #expect(!ChatSpoilerStateLogic.isExpanded(userValue: false, isActiveDefault: true))
    }

    @Test("Пользователь открыл в истории → остаётся открыт без стрима")
    func userExpandedOverridesInactive() {
        #expect(ChatSpoilerStateLogic.isExpanded(userValue: true, isActiveDefault: false))
    }

    @Test("Store: выбор по id спойлера, соседи независимы")
    func storeIsolatesSpoilers() {
        let store = ChatSpoilerStore()
        store.setExpanded(true, spoilerID: "m1#seg0")
        #expect(store.isExpanded(spoilerID: "m1#seg0", isActiveDefault: false))
        #expect(!store.isExpanded(spoilerID: "m1#seg2", isActiveDefault: false))
        #expect(store.isExpanded(spoilerID: "m1#seg2", isActiveDefault: true))
    }

    @Test("Store: reset очищает выбор (вход в чат — все закрыты)")
    func storeResetClearsChoices() {
        let store = ChatSpoilerStore()
        store.setExpanded(true, spoilerID: "m1#seg0")
        store.reset()
        #expect(!store.isExpanded(spoilerID: "m1#seg0", isActiveDefault: false))
        #expect(store.userValue(for: "m1#seg0") == nil)
    }

    @Test("Store: перезапись выбора последним действием пользователя")
    func storeLastWriteWins() {
        let store = ChatSpoilerStore()
        store.setExpanded(true, spoilerID: "m1#seg0")
        store.setExpanded(false, spoilerID: "m1#seg0")
        #expect(store.userValue(for: "m1#seg0") == false)
        #expect(!store.isExpanded(spoilerID: "m1#seg0", isActiveDefault: true))
    }
}
