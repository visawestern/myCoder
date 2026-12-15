import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Переименование чата должно обновить и плоский список, и кэши сайдбара
/// (по проектам и беспроектные) — иначе строки в несохраняемом проекте
/// продолжали показывать старое название (тот же класс бага, что и у
/// удаления, см. SidebarSessionRemovalLogicTests).
@Suite("Переименование чата в кэшах")
struct SidebarSessionRenameLogicTests {

    @Test("Переименование меняет заголовок только у нужного чата")
    func renamesOnlyTarget() {
        let sessions = [
            ChatSession(id: "keep", title: "Keep"),
            ChatSession(id: "target", title: "Old")
        ]
        let result = SidebarSessionRenameLogic.renaming(id: "target", title: "New", in: sessions)
        #expect(result.map(\.title) == ["Keep", "New"])
        #expect(result.map(\.id) == ["keep", "target"])
    }

    @Test("Переименование проходит по всем проектным кэшам")
    func renamesAcrossProjectCaches() {
        let caches: [String: [ChatSession]] = [
            "p1": [ChatSession(id: "target", title: "Old")],
            "p2": [
                ChatSession(id: "other", title: "Свой заголовок"),
                ChatSession(id: "target", title: "Old")
            ]
        ]
        let result = SidebarSessionRenameLogic.renaming(id: "target", title: "New", in: caches)
        #expect(result["p1"]?.map(\.title) == ["New"])
        #expect(result["p2"]?.map(\.title) == ["Свой заголовок", "New"])
    }

    @Test("Несуществующий id ничего не ломает")
    func unknownIDIsANoOp() {
        let sessions = [ChatSession(id: "a", title: "A")]
        #expect(SidebarSessionRenameLogic.renaming(id: "zzz", title: "B", in: sessions).map(\.title) == ["A"])
    }
}
