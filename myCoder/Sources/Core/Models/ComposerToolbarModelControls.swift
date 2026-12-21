/// The ordered model controls supplied to the composer view. Routing remains
/// visible in both modes; choosing per-role routing removes the single-model
/// controls without changing the model selections that would be shown again.
package struct ComposerToolbarModelControls {
    package enum Control: Hashable, Sendable {
        case routing, provider, model, parameters, forceAllTools, variant
    }

    package let ordered: [Control]
    package let routingUsesModelWidth: Bool

    package init(mode: ModelRoutingMode, hasModelParameters: Bool, hasVariants: Bool) {
        routingUsesModelWidth = mode == .perRole
        var controls: [Control] = [.routing]
        if mode == .single {
            controls += [.provider, .model]
            if hasModelParameters { controls += [.parameters, .forceAllTools] }
            if hasVariants { controls.append(.variant) }
        }
        ordered = controls
    }

    /// Only selectors competing for the normal secondary-selector widths.
    package var secondarySelectorCount: Int {
        ordered.filter { control in
            switch control {
            case .routing, .provider, .variant: return true
            case .model, .parameters, .forceAllTools: return false
            }
        }.count
    }

    package var hasParameters: Bool { ordered.contains(.parameters) }
}
