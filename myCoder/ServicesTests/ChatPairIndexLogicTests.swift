import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Нумерация «пар» в фиде сообщений: пара — это вопрос пользователя и
/// все ответы до следующего вопроса. Каждая строка чата получает номер
/// пары (у вопроса и его ответов он общий).
@Suite("Логика нумерации пар сообщений (ChatPairIndexLogic)")
struct ChatPairIndexLogicTests {

    private func m(_ id: String, role: MessageRole) -> Message {
        Message(id: id, role: role, content: id)
    }

    @Test("У user-сообщений и их ответов один номер пары")
    func userAndAnswersSharePair() {
        let messages = [
            m("u1", role: .user),
            m("a1", role: .assistant),
            m("a2", role: .assistant),
            m("u2", role: .user),
            m("a3", role: .assistant),
        ]
        let index = ChatPairIndexLogic.pairIndices(for: messages)
        #expect(index["u1"] == 0)
        #expect(index["a1"] == 0)
        #expect(index["a2"] == 0)
        #expect(index["u2"] == 1)
        #expect(index["a3"] == 1)
    }

    @Test("Первый ответ без предшествующего вопроса получает пару 0")
    func assistantFirstGetsPairZero() {
        let messages = [
            m("a0", role: .assistant),
            m("u1", role: .user),
            m("a1", role: .assistant),
        ]
        let index = ChatPairIndexLogic.pairIndices(for: messages)
        #expect(index["a0"] == 0)
        #expect(index["u1"] == 0)
        #expect(index["a1"] == 0)
    }

    @Test("Системные сообщения не создают новых пар")
    func systemMessagesDoNotCreatePairs() {
        let messages = [
            m("s", role: .system),
            m("u1", role: .user),
            m("a1", role: .assistant),
        ]
        let index = ChatPairIndexLogic.pairIndices(for: messages)
        #expect(index["s"] == 0)
        #expect(index["u1"] == 0)
        #expect(index["a1"] == 0)
    }

    @Test("Пустой фид даёт пустой словарь")
    func emptyFeed() {
        #expect(ChatPairIndexLogic.pairIndices(for: []).isEmpty)
    }

    /// - Input: хвост и старая страница.
    /// - Output: ключи строк хвоста те же после вставки и среза.
    /// - What: стабильность ключа кэша при подгрузке.
    /// - Dependencies: `ChatPairIndexLogic`.
    @Test("Ключ пары не меняется при подгрузке страницы сверху и срезе головы")
    func pairKeysStableAcrossWindowShifts() {
        let tail = [
            m("u5", role: .user),
            m("a5", role: .assistant),
            m("u6", role: .user),
            m("a6", role: .assistant),
        ]
        let older = [
            m("u3", role: .user),
            m("a3", role: .assistant),
            m("u4", role: .user),
            m("a4", role: .assistant),
        ]
        let before = ChatPairIndexLogic.pairKeys(for: tail)
        let afterPrepend = ChatPairIndexLogic.pairKeys(for: older + tail)
        for id in ["u5", "a5", "u6", "a6"] {
            #expect(before[id] == afterPrepend[id], "строка \(id) сохранила ключ")
        }
        // Вопрос и его ответы делят ключ, соседние пары — нет.
        #expect(afterPrepend["u5"] == afterPrepend["a5"])
        #expect(afterPrepend["u5"] != afterPrepend["u6"])
        // Номер пары от верха окна при этом сдвинулся — поэтому он не ключ.
        #expect(ChatPairIndexLogic.pairIndices(for: tail)["u5"]
            != ChatPairIndexLogic.pairIndices(for: older + tail)["u5"])
        let afterPrune = ChatPairIndexLogic.pairKeys(for: Array((older + tail).dropFirst(2)))
        #expect(afterPrune["a6"] == before["a6"])
    }

    /// - Input: строки-идентификаторы.
    /// - Output: одинаковый ключ для одинаковой строки.
    /// - What: FNV-1a не зависит от запуска.
    /// - Dependencies: `ChatPairIndexLogic.stableKey`.
    @Test("Ключ детерминирован между запусками")
    func stableKeyIsDeterministic() {
        #expect(ChatPairIndexLogic.stableKey("u1") == ChatPairIndexLogic.stableKey("u1"))
        #expect(ChatPairIndexLogic.stableKey("u1") != ChatPairIndexLogic.stableKey("u2"))
        #expect(ChatPairIndexLogic.stableKey("") == Int(bitPattern: UInt(0xcbf29ce484222325)))
    }
}

