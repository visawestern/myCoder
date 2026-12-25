import Foundation
import SwiftUI
import MyCoderCore

/// The ordinary window's passive left/center/right geometry. Active views
/// remain in ContentView and are mounted only by its unchanged predicates.
@MainActor
package struct WorkspacePanelShell<Sidebar: View, SidebarResize: View, Center: View, RightProjects: View>: View {
    private let sidebarVisible: Bool
    private let sidebarWidth: Binding<Double>
    private let admitsActiveWorkspace: @MainActor () -> Bool
    private let showingProjects: @MainActor () -> Bool
    private let consoleVisible: @MainActor () -> Bool
    private let hasSelectedChat: @MainActor () -> Bool
    private let borderColor: Color
    private let backgroundColor: Color
    private let chatExportWindowID: UUID?
    private let sidebar: @MainActor () -> Sidebar
    private let sidebarResize: @MainActor () -> SidebarResize
    private let center: @MainActor () -> Center
    private let rightProjects: @MainActor () -> RightProjects

    package init(sidebarVisible: Bool, sidebarWidth: Binding<Double>,
                 admitsActiveWorkspace: @escaping @MainActor () -> Bool, showingProjects: @escaping @MainActor () -> Bool,
                 consoleVisible: @escaping @MainActor () -> Bool, hasSelectedChat: @escaping @MainActor () -> Bool,
                 borderColor: Color, backgroundColor: Color, chatExportWindowID: UUID?,
                 @ViewBuilder sidebar: @escaping @MainActor () -> Sidebar,
                 @ViewBuilder sidebarResize: @escaping @MainActor () -> SidebarResize,
                 @ViewBuilder center: @escaping @MainActor () -> Center,
                 @ViewBuilder rightProjects: @escaping @MainActor () -> RightProjects) {
        self.sidebarVisible = sidebarVisible
        self.sidebarWidth = sidebarWidth
        self.admitsActiveWorkspace = admitsActiveWorkspace
        self.showingProjects = showingProjects
        self.consoleVisible = consoleVisible
        self.hasSelectedChat = hasSelectedChat
        self.borderColor = borderColor
        self.backgroundColor = backgroundColor
        self.chatExportWindowID = chatExportWindowID
        self.sidebar = sidebar
        self.sidebarResize = sidebarResize
        self.center = center
        self.rightProjects = rightProjects
    }

    package var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                sidebar().frame(width: sidebarWidth.wrappedValue)
                sidebarResize()
            }

            // The center never dictates a minimum window width. Long chat
            // contents are clipped inside it instead of pushing either sidebar.
            center()
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .layoutPriority(-1)
                .environment(\.chatExportWindowID, chatExportWindowID)

            // Preserve the short-circuit: no selected-chat lookup when the
            // window's active content or visible projects slot is ineligible.
            if admitsActiveWorkspace(), showingProjects(), !consoleVisible(), hasSelectedChat() {
                Rectangle()
                    .fill(borderColor)
                    .frame(width: 1)
                rightProjects().frame(width: 300)
            }
        }
        .background(backgroundColor)
    }
}

/// The real center shell's original passive panel placement. The right
/// console overlays the chat (no width reduction); the bottom console and
/// terminal occupy their existing fixed-height slots. Caller owns all data,
/// controls and active views through the original lazy content closures.
@MainActor
package struct WorkspaceCenterPanelShell<Top: View, Main: View, ConsoleResize: View,
                                         Console: View, Terminal: View, Status: View>: View {
    private let consoleWidth: Binding<Double>
    private let borderColor: Color
    private let consoleSessionID: @MainActor (ConsolePlacement) -> String?
    private let terminalVisible: @MainActor () -> Bool
    private let top: @MainActor () -> Top
    private let main: @MainActor () -> Main
    private let consoleResize: @MainActor () -> ConsoleResize
    private let console: @MainActor (String) -> Console
    private let terminal: @MainActor () -> Terminal
    private let status: @MainActor () -> Status

    package init(consoleWidth: Binding<Double>, borderColor: Color,
                 consoleSessionID: @escaping @MainActor (ConsolePlacement) -> String?, terminalVisible: @escaping @MainActor () -> Bool,
                 @ViewBuilder top: @escaping @MainActor () -> Top,
                 @ViewBuilder main: @escaping @MainActor () -> Main,
                 @ViewBuilder consoleResize: @escaping @MainActor () -> ConsoleResize,
                 @ViewBuilder console: @escaping @MainActor (String) -> Console,
                 @ViewBuilder terminal: @escaping @MainActor () -> Terminal,
                 @ViewBuilder status: @escaping @MainActor () -> Status) {
        self.consoleWidth = consoleWidth
        self.borderColor = borderColor
        self.consoleSessionID = consoleSessionID
        self.terminalVisible = terminalVisible
        self.top = top
        self.main = main
        self.consoleResize = consoleResize
        self.console = console
        self.terminal = terminal
        self.status = status
    }

    package var body: some View {
        VStack(spacing: 0) {
            top()
            main()
                .overlay(alignment: .trailing) {
                    if let sessionID = consoleSessionID(.rightSidebar) {
                        HStack(spacing: 0) {
                            consoleResize()
                            console(sessionID).frame(width: consoleWidth.wrappedValue)
                        }
                    }
                }

            if let sessionID = consoleSessionID(.bottomPanel) {
                Rectangle().fill(borderColor).frame(height: 1)
                console(sessionID).frame(height: 220)
            }

            if terminalVisible() {
                Rectangle().fill(borderColor).frame(height: 1)
                terminal().frame(height: 240)
            }

            status()
        }
    }
}
