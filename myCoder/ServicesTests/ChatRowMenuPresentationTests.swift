import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Sidebar chat menu labels and order")
struct ChatRowMenuPresentationTests {
    @Test("A project row has the full contextual actions and no duplicate pin",
          arguments: [AppLanguage.english, .russian])
    func projectMenu(language: AppLanguage) {
        let items = ChatRowMenuLogic.items(hasFinderTarget: true, hasNewTask: true, canPin: false)
        #expect(items == [
            .rename, .shareTranscript, .copyID, .exportTranscript, .divider,
            .showInFinder, .newTask, .archive, .divider, .delete
        ])

        let expected = language == .english ? [
            "Rename…", "Share transcript", "Copy chat ID", "Export transcript…", "",
            "Show in Finder", "New task", "Archive", "", "Delete…"
        ] : [
            "Переименовать…", "Поделиться расшифровкой", "Копировать ID чата", "Экспортировать расшифровку…", "",
            "Показать в Finder", "Новая задача", "Архивировать", "", "Удалить…"
        ]
        #expect(items.map { $0.buttonTitle(isPinned: true, language: language) } == expected)
    }

    @Test("The standalone row switches the pin caption without changing the rest of the menu",
          arguments: [AppLanguage.english, .russian])
    func standalonePinMenu(language: AppLanguage) {
        let items = ChatRowMenuLogic.items(hasFinderTarget: false, hasNewTask: false, canPin: true)
        #expect(items == [.rename, .shareTranscript, .copyID, .exportTranscript, .archive, .pin, .divider, .delete])

        let before = items.map { $0.buttonTitle(isPinned: false, language: language) }
        let after = items.map { $0.buttonTitle(isPinned: true, language: language) }
        let changed = before.indices.filter { before[$0] != after[$0] }
        #expect(changed.map { items[$0] } == [.pin])
        let pinIndex = items.firstIndex(of: .pin)
        #expect(pinIndex.map { before[$0] } == (language == .english ? "Pin chat to top" : "Закрепить чат сверху"))
        #expect(pinIndex.map { after[$0] } == (language == .english ? "Unpin chat" : "Открепить чат"))
        #expect(after.last == (language == .english ? "Delete…" : "Удалить…"))
    }
}
