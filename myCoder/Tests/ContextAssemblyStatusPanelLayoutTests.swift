import AppKit
import SwiftUI
import Testing
@testable import myCoder
import MyCoderTestSupport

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

    /// C7 (2026-12-12): строка состояния появлялась на время сборки или
    /// загрузки истории и исчезала — композер менял высоту, чат прыгал.
    @Test("Пустая строка, загрузка и сборка занимают одну высоту")
    func statusLineHeightIsConstant() {
        func height(_ panel: ContextAssemblyStatusPanel) -> CGFloat {
            NSHostingView(rootView: panel.frame(width: 500)).fittingSize.height
        }
        let empty = height(ContextAssemblyStatusPanel(log: .empty))
        let loading = height(ContextAssemblyStatusPanel(log: .empty, isLoadingMessages: true))
        let compiling = height(ContextAssemblyStatusPanel(log: .empty, isCompiling: true,
                                                          currentStage: "Читаю память"))
        #expect(empty > 0, "пустая строка обязана держать место")
        #expect(abs(empty - loading) < 0.5, "загрузка сдвигает чат: \(empty) → \(loading)")
        #expect(abs(empty - compiling) < 0.5, "сборка сдвигает чат: \(empty) → \(compiling)")
    }

    /// C8 (2026-12-12): раскрытая цель вставлялась в стек композера, и
    /// нижняя панель вырастала. Теперь она обязана быть overlay-карточкой.
    @Test("Раскрытая цель рисуется поверх, а не в стеке композера")
    func goalDetailsFloatAboveComposer() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/GoalStatusPanel.swift")
        #expect(source.contains(".floatingAbove(isPresented: isExpanded) {\n                        floatingDetails(for: goal)"))
        // F1: alignment guide в overlay игнорировался — карточка ложилась на поле ввода.
        #expect(!source.contains("alignmentGuide(.top)"))
        let journal = try RepoRoot.inputViewsSourceText
        #expect(journal.contains(".floatingAbove(isPresented: isExpanded)"))
        #expect(!journal.contains("alignmentGuide(.top) { $0[.bottom] }"))
        #expect(!source.contains("if isExpanded {\n                        Divider()"))
    }

    /// F2 (2026-12-12): широкий центр выталкивал сайдбары за край экрана.
    @Test("Центр окна сжимается и не раздвигает рамки")
    func centerColumnNeverPushesSidebars() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ContentView.swift")
        #expect(source.contains(".frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)\n            .clipped()\n            .layoutPriority(-1)"))
    }
}
