import Testing
import Foundation
@testable import MyCoderCore

@Suite("Сжатие запроса при переполнении контекста (книга, п. 1.2)")
struct ContextOverflowTrimLogicTests {

    private func history(_ count: Int) -> [DirectChatMessage] {
        var messages = [DirectChatMessage(role: "system", content: "rules")]
        for i in 0..<count {
            messages.append(DirectChatMessage(role: i % 2 == 0 ? "user" : "assistant", content: "turn \(i)"))
        }
        return messages
    }

    @Test("Оставляются последние реплики, системное сообщение и пометка")
    func trimsOldest() throws {
        let trimmed = try #require(ContextOverflowTrimLogic.trim(history(8), keepLast: 4))
        let nonSystem = trimmed.filter { $0.role != "system" }
        #expect(nonSystem.count == 4)
        #expect(nonSystem.last?.content == "turn 7")
        #expect(trimmed.first?.content == "rules")
        #expect(trimmed.contains { $0.content == ContextOverflowTrimLogic.omissionNote })
        // Пометка ровно одна.
        #expect(trimmed.filter { $0.content == ContextOverflowTrimLogic.omissionNote }.count == 1)
    }

    @Test("Нечего выбрасывать — nil, запрос не портится")
    func nothingToTrim() {
        #expect(ContextOverflowTrimLogic.trim(history(3), keepLast: 4) == nil)
        #expect(ContextOverflowTrimLogic.trim([DirectChatMessage(role: "user", content: "only")], keepLast: 1) == nil)
    }

    @Test("Минимум сохраняется даже при крошечном keepLast")
    func minimumKept() throws {
        let trimmed = try #require(ContextOverflowTrimLogic.trim(history(10), keepLast: 1))
        #expect(trimmed.filter { $0.role != "system" && $0.content != ContextOverflowTrimLogic.omissionNote }.count
                == ContextOverflowTrimLogic.minimumKept)
    }

    @Test("Следующий шаг сжатия вдвое меньше и не ниже минимума")
    func nextKeepLast() {
        #expect(ContextOverflowTrimLogic.nextKeepLast(current: 16) == 8)
        #expect(ContextOverflowTrimLogic.nextKeepLast(current: 8) == ContextOverflowTrimLogic.minimumKept)
        #expect(ContextOverflowTrimLogic.nextKeepLast(current: ContextOverflowTrimLogic.minimumKept) == nil)
    }
}
