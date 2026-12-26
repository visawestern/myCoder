import CoreGraphics

/// Widths include chip insets. Reserve the complete right-hand group before
/// choosing whether secondary menus can afford text. The send button never
/// competes with a model identifier for its last few points.
package struct ComposerToolbarLayout: Equatable {
    package let selectorWidth: CGFloat
    package let routingWidth: CGFloat
    package let providerWidth: CGFloat
    package let modelWidth: CGFloat
    package let compactSecondary: Bool
    package let compactRouting: Bool
    package let compactProvider: Bool
    package let wraps: Bool
    package let scrollsLeadingControls: Bool
    package let separatesSendActions: Bool
    package let scrollsModelControls: Bool
    private let measuredWidth: CGFloat

    package static let plusWidth: CGFloat = 22
    package static let contextWidth: CGFloat = 36
    package static let parametersWidth: CGFloat = 24
    package static let toolsWidth: CGFloat = 22
    package static let sendWidth: CGFloat = 30
    package static let compactSelectorWidth: CGFloat = 34
    package static let minTextSelectorWidth: CGFloat = 92
    package static let minModelWidth: CGFloat = 48
    package static let spacerMin: CGFloat = 8
    package static let trailingInset: CGFloat = 4
    private static let routingLabelWidth: CGFloat = 94
    private static let providerLabelWidth: CGFloat = 124
    private static let readableModelWidth: CGFloat = 82

    /// - Input: available width, zoom, secondary controls, routing mode and actions.
    /// - Output: the bounds for each selector, including its border and padding.
    /// - What: compact the left menus first, then routing and provider independently.
    ///   At very small widths move the model controls and Send to their own line.
    /// - Dependencies: InputLayout.
    package static func make(containerWidth: CGFloat, scale: CGFloat, secondaryCount: Int,
                             hasParameters: Bool, isLoading: Bool,
                             routingUsesModelWidth: Bool = false, hasVariant: Bool = false) -> Self {
        let gaps = InputLayout.toolbarSpacing
        let cap = InputLayout.composerSelectorMaxWidth * scale
        let icon = compactSelectorWidth * scale
        let single = !routingUsesModelWidth
        let variantCount = hasVariant ? 1 : 0
        let leftCount = max(0, secondaryCount - (single ? 2 : 1) - variantCount)
        let auxiliary = CGFloat(leftCount + variantCount)
        let leftFixed = (plusWidth + contextWidth + spacerMin) * scale + CGFloat(leftCount + 2) * gaps
        let sendCount = isLoading ? 2 : 1
        let actionCount = (hasParameters ? 2 : 0) + sendCount
        let rightFixed = (trailingInset + (hasParameters ? parametersWidth + toolsWidth : 0)
                          + CGFloat(sendCount) * sendWidth) * scale
            + CGFloat(actionCount + variantCount + (single ? 2 : 0)) * gaps
        let width = containerWidth > 0 ? containerWidth : .greatestFiniteMagnitude
        let minimum = (single ? 2 * icon : 0) + readableModelWidth * scale
        let wraps = width < leftFixed + rightFixed + auxiliary * icon + minimum + gaps
        let available = max(0, width - rightFixed - (wraps ? 0 : leftFixed + gaps))
        let secondary = wraps ? CGFloat(variantCount) : auxiliary
        let preferred = single ? (routingLabelWidth + providerLabelWidth + readableModelWidth) * scale : cap
        let compact = wraps || available < preferred + secondary * minTextSelectorWidth * scale
        let selector = compact ? icon : min(cap, (available - preferred) / max(1, secondary))
        let remaining = available - secondary * selector
        let hideRoute = single && remaining < preferred
        let route = single ? (hideRoute ? icon : routingLabelWidth * scale) : min(cap, remaining)
        let hideProvider = single && remaining - route < (providerLabelWidth + readableModelWidth) * scale
        let providerBudget = min(cap, max(providerLabelWidth * scale, remaining - route - cap))
        let provider = single ? (hideProvider ? icon : providerBudget) : 0
        let model = single ? min(cap, max(minModelWidth * scale, remaining - route - provider)) : 0
        let leadingWidth = leftFixed + CGFloat(leftCount) * selector + trailingInset * scale
        let rightRowWidth = rightFixed + route + provider + model + CGFloat(variantCount) * selector
        let sendGroupWidth = CGFloat(sendCount) * (sendWidth * scale + gaps)
        // A real 900pt window can leave as little as 150pt for this toolbar.
        // Don't let the fixed-width selector group push Queue/Stop out of the clipped center.
        let separatesSend = wraps && rightRowWidth > width
        return Self(selectorWidth: selector, routingWidth: route, providerWidth: provider, modelWidth: model,
                    compactSecondary: compact, compactRouting: hideRoute, compactProvider: hideProvider, wraps: wraps,
                    scrollsLeadingControls: wraps && leadingWidth > width, separatesSendActions: separatesSend,
                    scrollsModelControls: separatesSend && rightRowWidth - sendGroupWidth > width,
                    measuredWidth: width)
    }

    /// - Input: the same control counts and zoom as the measured toolbar.
    /// - Output: the largest visible row width, or the total for a single row.
    /// - What: account for all adjacent gaps, including the tools action and stop.
    /// - Dependencies: InputLayout.
    package func totalWidth(scale: CGFloat, secondaryCount: Int, hasParameters: Bool,
                            isLoading: Bool, hasVariant: Bool = false) -> CGFloat {
        let single = providerWidth > 0
        let leading = max(0, secondaryCount - (single ? 2 : 1) - (hasVariant ? 1 : 0))
        let left = (Self.plusWidth + Self.contextWidth + Self.spacerMin) * scale
            + CGFloat(leading) * selectorWidth + CGFloat(leading + 2) * InputLayout.toolbarSpacing
        let sendCount = isLoading ? 2 : 1
        let rightCount = (single ? 3 : 1) + (hasVariant ? 1 : 0) + (hasParameters ? 2 : 0) + sendCount
        let actions = Self.trailingInset + Self.sendWidth * CGFloat(sendCount)
            + (hasParameters ? Self.parametersWidth + Self.toolsWidth : 0)
        let right = routingWidth + providerWidth + modelWidth + (hasVariant ? selectorWidth : 0)
            + scale * actions + CGFloat(rightCount - 1) * InputLayout.toolbarSpacing
        guard wraps else { return left + InputLayout.toolbarSpacing + right }
        let leftWithInset = left + Self.trailingInset * scale
        let leftVisible = scrollsLeadingControls ? min(leftWithInset, measuredWidth) : leftWithInset
        guard separatesSendActions else { return max(leftVisible, right) }
        let modelNatural = right - CGFloat(sendCount) * (Self.sendWidth * scale + InputLayout.toolbarSpacing)
        let modelVisible = scrollsModelControls ? min(modelNatural, measuredWidth) : modelNatural
        let sendOnly = (Self.trailingInset + CGFloat(sendCount) * Self.sendWidth) * scale
            + CGFloat(sendCount - 1) * InputLayout.toolbarSpacing
        return max(leftVisible, modelVisible, sendOnly)
    }
}
