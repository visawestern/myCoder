import Observation
import SwiftUI

/// An ordinary mounted window owns its panel geometry; preferences only seed new windows.
@MainActor
@Observable
package final class WorkspacePanelWidthPresentation {
    package enum Panel { case sidebar, console }
    private var sidebar: Double?
    private var console: Double?

    package init() {}

    /// - Input: existing persisted left/right widths.
    /// - Output: one stable local seed per panel.
    /// - What: never rewrites a previously mounted window or persists anything.
    /// - Dependencies: observation.
    package func seed(sidebar: Double, console: Double) {
        if self.sidebar == nil { self.sidebar = sidebar }
        if self.console == nil { self.console = console }
    }

    /// - Input: a target panel and the pre-existing persisted width binding.
    /// - Output: scene-local width backed by the unchanged old preference writes.
    /// - What: a resize changes only this mounted window; new windows inherit the last stored preference.
    /// - Dependencies: SwiftUI Binding.
    package func binding(for panel: Panel, persisted: Binding<Double>) -> Binding<Double> {
        Binding(get: {
            switch panel {
            case .sidebar: return self.sidebar ?? persisted.wrappedValue
            case .console: return self.console ?? persisted.wrappedValue
            }
        }, set: { value in
            switch panel {
            case .sidebar: self.sidebar = value
            case .console: self.console = value
            }
            persisted.wrappedValue = value
        })
    }
}
