/// The render inputs of a reasoning spoiler, independent of state changes and loading.
package struct ThinkingSpoilerPresentation: Sendable {
    package let headerSuffix: String
    /// Nil means the view does not mount a Markdown body.
    package let markdownText: String?

    /// - Input: in-memory reasoning, expansion state, and whether the body can be opened.
    /// - Output: the text for the header and the optional Markdown body.
    /// - What: a closed spoiler uses only one preview line; an open one keeps the entire body as-is.
    /// - Dependencies: `SpoilerHeaderPreviewLogic`; does not request or load text.
    package init(reasoning: String, isExpanded: Bool, canExpand: Bool) {
        if isExpanded {
            headerSuffix = ""
            // Preserve the empty body slot of an open, lazily loaded spoiler.
            markdownText = canExpand ? reasoning : nil
        } else {
            headerSuffix = SpoilerHeaderPreviewLogic.headerSuffix(
                isExpanded: false, preview: SpoilerHeaderPreviewLogic.firstLine(of: reasoning)
            )
            markdownText = nil
        }
    }
}
