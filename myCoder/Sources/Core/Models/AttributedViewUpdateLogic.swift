import Foundation

/// Work required to place a newly rendered string in an existing text view.
package enum AttributedViewUpdateLogic {
    /// - Input: new render, the last render object and callbacks for identity and content.
    /// - Output: whether the view needs to replace its text storage.
    /// - What: on a cache hit, skip any look at text storage; otherwise keep the new identity
    ///   before asking whether its content differs, including attributes.
    /// - Dependencies: `NSAttributedString`.
    package static func needsReplacement(
        _ next: NSAttributedString,
        previous: NSAttributedString?,
        didReceive: (NSAttributedString) -> Void,
        contentMatches: (NSAttributedString) -> Bool
    ) -> Bool {
        guard previous !== next else { return false }
        didReceive(next)
        return !contentMatches(next)
    }
}
