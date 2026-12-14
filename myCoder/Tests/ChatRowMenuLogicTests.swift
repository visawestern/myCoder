import Testing
import Foundation
@testable import myCoder

/// Состав контекстного меню строки чата — чистая логика без SwiftUI.
/// Owner report 2026-12-14: у чата без проекта меню было обрезано до
/// «Copy chat ID»/«Pin», без удаления и остальных действий.
@Suite("Строка чата — полное контекстное меню")
struct ChatRowMenuLogicTests {

    @Test("чат без проекта: rename/share/export/archive/pin/delete")
    func projectlessMenuIsFull() {
        let items = ChatRowMenuLogic.items(
            hasFinderTarget: false, hasNewTask: false, canPin: true
        )
        #expect(items == [
            .rename, .shareTranscript, .copyID, .exportTranscript,
            .archive, .pin, .divider, .delete
        ])
        #expect(items.last == .delete, "удаление — последним пунктом меню")
    }

    @Test("чат проекта: finder и new task в блоке после экспорта")
    func projectMenuIncludesWorkspaceActions() {
        let items = ChatRowMenuLogic.items(
            hasFinderTarget: true, hasNewTask: true, canPin: false
        )
        #expect(items == [
            .rename, .shareTranscript, .copyID, .exportTranscript,
            .divider, .showInFinder, .newTask, .archive, .divider, .delete
        ])
    }

    @Test("без finder/new task блок-разделитель не появляется")
    func menuOmitsEmptyGroup() {
        let items = ChatRowMenuLogic.items(
            hasFinderTarget: false, hasNewTask: false, canPin: false
        )
        #expect(items == [
            .rename, .shareTranscript, .copyID, .exportTranscript,
            .archive, .divider, .delete
        ])
    }

    @Test("Show in Finder: только существующий абсолютный путь, standalone скрыт")
    func finderTargetRules() {
        #expect(SessionRowActions.showInFinderURL(directory: "") == nil)
        #expect(SessionRowActions.showInFinderURL(directory: ChatSession.standaloneProjectKey) == nil)
        #expect(SessionRowActions.showInFinderURL(directory: "relative/path") == nil)
        #expect(SessionRowActions.showInFinderURL(directory: "/tmp/mycoder-live-check")?.path
                == "/tmp/mycoder-live-check")
    }
}
