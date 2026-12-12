import AppKit
import SwiftUI
import Testing
@testable import myCoder

/// Регрессия owner-report 2026-12-12: раскрытие строки состояния (журнала
/// сборки контекста) изменяло высоту нижней панели, и лента чата прыгала.
/// Журнал обязан быть всплывающим слоем: высота панели одинакова в обоих
/// состояниях спойлера.
@MainActor
@Suite("ContextAssemblyStatusPanel — журнал поверх чата")
struct ContextAssemblyStatusPanelLayoutTests {

    @Test("Раскрытый журнал не увеличивает высоту нижней панели")
    func expandingJournalDoesNotResizePanel() {
        var log = ContextAssemblyLogLogic.begin(message: "почини кнопку", projectRoot: "/tmp/project")
        log = ContextAssemblyLogLogic.start(
            key: ContextAssemblyLogLogic.indexKey,
            title: "Индекс проекта",
            request: "Корень проекта: /tmp/project",
            processing: "Читаю индекс",
            in: log
        )
        log = ContextAssemblyLogLogic.start(
            key: ContextAssemblyLogLogic.memoryKey,
            title: "Память проекта",
            request: "Ищу заметки",
            processing: "Читаю память",
            in: log
        )

        let collapsed = NSHostingView(
            rootView: ContextAssemblyStatusPanel(log: log).frame(width: 500))
        let expanded = NSHostingView(
            rootView: ContextAssemblyStatusPanel(log: log, startsExpanded: true)
                .frame(width: 500))

        let collapsedHeight = collapsed.fittingSize.height
        let expandedHeight = expanded.fittingSize.height

        #expect(collapsedHeight > 0)
        // Только строка-заголовок: журнал рисуется overlay'ем и не входит
        // в размер панели.
        #expect(collapsedHeight < 80)
        #expect(abs(collapsedHeight - expandedHeight) < 0.5,
                "раскрытие сдвигает чат: \(collapsedHeight) → \(expandedHeight)")
    }
}
