import Foundation
import Testing
@testable import MyCoderCore
import MyCoderTestSupport

/// Вертикальный пагинатор чата (`UserMessageNavigator`): стрелки вверх/вниз —
/// крупные, с явным зазором от кружков, и двигают ВЫБОР внутри пагинатора,
/// а не прыгают по страницам чата (owner 2026-12-08). Переход по-прежнему
/// только по клику по кружку.
@Suite("UserMessageNavigator: стрелки выбирают, кружки прыгают")
struct UserMessageNavigatorPagingTests {

    private func navigatorSource() throws -> String {
        try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/UserMessageNavigator.swift")
    }

    @Test("Кнопки вверх/вниз крупнее кружков и отделены зазором от списка")
    func stepButtonsAreBiggerWithMargins() throws {
        let source = try navigatorSource()
        // Было 18x14 при шрифте 8 — владелец не попадал и путал с кружками.
        #expect(source.contains(".frame(width: 30, height: 24)"))
        #expect(source.contains(".interfaceFont(size: 12, weight: .semibold)"))
        #expect(source.contains(".padding(.bottom, 10)"),
                "верхняя кнопка отделена от кружков зазором")
        #expect(source.contains(".padding(.top, 10)"),
                "нижняя кнопка отделена от кружков зазором")
        #expect(source.contains(".frame(width: 36)"), "контейнер шире самих кнопок")
    }

    @Test("Стрелки двигают курсор выбора и не прыгают по чату")
    func arrowsMoveCursorOnly() throws {
        let source = try navigatorSource()
        #expect(source.contains("moveCursor(direction: .up, using: scrollProxy)"))
        #expect(source.contains("moveCursor(direction: .down, using: scrollProxy)"))
        #expect(source.contains("@State private var cursorID: String?"))
        #expect(!source.contains("jump(direction:"),
                "старое поведение: стрелка сразу вызывала onSelect (прыжок по страницам)")
    }

    @Test("Клик по кружку по-прежнему единственный переход по чату")
    func dotTapStillJumps() throws {
        let source = try navigatorSource()
        #expect(source.contains("onSelect(entry.id)"))
        #expect(source.contains("cursorID = entry.id"),
                "тап по кружку фиксирует курсор на выбранной записи")
    }

    @Test("Окно пагинатора строится вокруг курсора, а не только текущего сообщения")
    func windowFollowsCursor() throws {
        let source = try navigatorSource()
        #expect(source.contains("currentIndex: effectiveIndex ?? 0"))
        #expect(source.contains("guard let id = cursorID ?? currentMessageID"))
    }
}
