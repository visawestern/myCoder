import Testing
import MyCoderCore
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite("Положение и открытие консоли чата")
struct ChatConsoleLayoutBehaviorTests {
    @Test("Консоль читает только текущий чат и только в активном месте", arguments: ConsolePlacement.allCases)
    func placementAndSelection(placement: ConsolePlacement) {
        let layout = LayoutState(defaults: TestDefaults("console-slot"))
        layout.consolePlacement = placement
        var selection: String? = "chat-A"
        var selectionReads = 0
        func readSelection() -> String? {
            selectionReads += 1
            return selection
        }

        #expect(layout.consoleSessionID(at: placement, selectedSessionID: readSelection()) == nil)
        #expect(selectionReads == 0)
        layout.activateConsole(.toolbar(hasSelectedChat: true))
        #expect(layout.consoleSessionID(at: placement.toggled, selectedSessionID: readSelection()) == nil)
        #expect(selectionReads == 0)
        #expect(layout.consoleSessionID(at: placement, selectedSessionID: readSelection()) == "chat-A")
        #expect(selectionReads == 1)

        selection = "chat-B"
        #expect(layout.consoleSessionID(at: placement, selectedSessionID: readSelection()) == "chat-B")
        selection = nil
        #expect(layout.consoleSessionID(at: placement, selectedSessionID: readSelection()) == nil)
        #expect(selectionReads == 3)

        selection = "chat-B"
        layout.consolePlacement = placement.toggled
        #expect(layout.consoleSessionID(at: placement, selectedSessionID: readSelection()) == nil)
        #expect(selectionReads == 3)
        #expect(layout.consoleSessionID(at: placement.toggled, selectedSessionID: readSelection()) == "chat-B")
        #expect(selectionReads == 4)
    }

    enum RightPane: CaseIterable, Sendable {
        case hidden, projects, console
    }

    @Test("Панель инструментов переключает консоль только при выбранном чате",
          arguments: RightPane.allCases, [true, false])
    func toolbarSwitchesOnce(initial: RightPane, selected: Bool) {
        let layout = makeLayout(initial: initial)
        layout.activateConsole(.toolbar(hasSelectedChat: selected))
        #expect(layout.consoleVisible == (selected ? initial != .console : initial == .console))
        #expect(layout.showGoal == (!selected && initial == .projects))
        #expect(!layout.sidebarVisible)
        #expect(layout.showTerminal)
        #expect(layout.consolePlacement == .bottomPanel)
        #expect(layout.defaults.bool(forKey: LayoutState.showGoalKey) == layout.showGoal)
    }

    @Test("Индикатор генерации открывает консоль; повторное нажатие не закрывает её",
          arguments: RightPane.allCases)
    func indicatorOnlyOpens(initial: RightPane) {
        let layout = makeLayout(initial: initial)
        for _ in 0..<2 {
            layout.activateConsole(.generationIndicator)
            #expect(layout.consoleVisible)
            #expect(!layout.showGoal)
            #expect(!layout.sidebarVisible)
            #expect(layout.showTerminal)
            #expect(layout.consolePlacement == .bottomPanel)
            #expect(!layout.defaults.bool(forKey: LayoutState.showGoalKey))
        }
    }

    private func makeLayout(initial: RightPane) -> LayoutState {
        let layout = LayoutState(defaults: TestDefaults("console-control"))
        layout.sidebarVisible = false
        layout.showTerminal = true
        layout.consolePlacement = .bottomPanel
        layout.showGoal = initial == .projects
        layout.consoleVisible = initial == .console
        return layout
    }

    @Test("Изолированные раскладки восстанавливают только свои настройки")
    func restoreKeepsNamedDomainsSeparate() {
        withTestDefaults("console-layout-isolation") { firstDefaults in
            withTestDefaults("console-layout-isolation") { secondDefaults in
                firstDefaults.set(ConsolePlacement.bottomPanel.rawValue, forKey: LayoutState.consolePlacementKey)
                firstDefaults.set(true, forKey: LayoutState.showGoalKey)
                secondDefaults.set(ConsolePlacement.rightSidebar.rawValue, forKey: LayoutState.consolePlacementKey)
                secondDefaults.set(false, forKey: LayoutState.showGoalKey)

                let first = LayoutState(defaults: firstDefaults)
                let second = LayoutState(defaults: secondDefaults)
                first.restore()
                second.restore()
                #expect(first.consolePlacement == .bottomPanel)
                #expect(first.showGoal)
                #expect(second.consolePlacement == .rightSidebar)
                #expect(!second.showGoal)

                first.consolePlacement = .rightSidebar
                first.showGoal = false
                second.consolePlacement = .bottomPanel
                second.showGoal = true

                let firstReopened = LayoutState(defaults: firstDefaults)
                let secondReopened = LayoutState(defaults: secondDefaults)
                firstReopened.restore()
                secondReopened.restore()
                #expect(firstReopened.consolePlacement == .rightSidebar)
                #expect(!firstReopened.showGoal)
                #expect(secondReopened.consolePlacement == .bottomPanel)
                #expect(secondReopened.showGoal)
            }
        }
    }
}
