/// Presentation of the two settings tabs concerned with context configuration.
/// The Agent tab chooses context modes; Indexing configures repository indexing.
package enum ContextConfigurationPane: Equatable {
    package struct ModeRow: Equatable {
        package let mode: ContextMode
        package let titleKey: AppLocalizationKey
        package let descriptionKey: AppLocalizationKey

        fileprivate init(mode: ContextMode) {
            self.mode = mode
            switch mode {
            case .normal:
                titleKey = .locContextModeNormal
                descriptionKey = .locContextModeNormalDescription
            case .pointContext:
                titleKey = .locPointContext
                descriptionKey = .locPointContextDescription
            case .orchestrator:
                titleKey = .locContextModeOrchestrator
                descriptionKey = .locContextModeOrchestratorDescription
            }
        }
    }

    case agent(modeRows: [ModeRow])
    case indexing

    /// - Input: the selected settings tab.
    /// - Output: the pane and its display data; nil for unrelated tabs.
    /// - What: the Agent pane supplies the three mode choices; the Indexing pane never contains them.
    /// - Dependencies: `SettingsTab`, `ContextMode.allCases`.
    package static func forTab(_ tab: SettingsTab) -> Self? {
        switch tab {
        case .agent:
            return .agent(modeRows: ContextMode.allCases.map(ModeRow.init))
        case .indexing:
            return .indexing
        default:
            return nil
        }
    }
}
