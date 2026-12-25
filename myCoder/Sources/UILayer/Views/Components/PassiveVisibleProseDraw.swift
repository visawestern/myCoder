import AppKit
import Foundation

/// Narrow native timing endpoint. It is deliberately not a compositor, frame
/// or whole-chat metric: only a nonempty laid-out prose glyph in the dirty
/// viewport of a visible native window's real draw can settle a sample.
@MainActor
package enum PassiveVisibleProseDraw {
    /// - Input: the actual existing text view after AppKit's draw, dirty rect.
    /// - Output: whether an eligible visible prose glyph was drawn.
    /// - What: no new layout, no whole-document search, no offscreen bitmap.
    /// - Dependencies: AppKit window and current drawing context.
    package static func containsVisibleGlyph(_ view: NSTextView, dirtyRect: NSRect) -> Bool {
        guard NSGraphicsContext.current?.isDrawingToScreen == true,
              let window = view.window, window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible),
              !view.isHiddenOrHasHiddenAncestor,
              let clip = view.enclosingScrollView?.contentView, clip.window === window else { return false }
        let viewport = view.convert(clip.bounds, from: clip)
        let visible = view.visibleRect.intersection(viewport).intersection(dirtyRect)
        return containsLaidOutProseGlyph(view, visible: visible)
    }

    /// - Input: an already-laid-out native text surface and clipped dirty rect.
    /// - Output: positive visible-prose glyph evidence, or false if uncertain.
    /// - What: bounded inspection of at most 64 already laid-out glyphs;
    ///   whitespace, control, null, hidden and nonintersecting glyphs do not count.
    /// - Dependencies: TextKit no-additional-layout glyph range.
    static func containsLaidOutProseGlyph(_ view: NSTextView, visible: NSRect) -> Bool {
        guard !visible.isNull, !visible.isEmpty,
              visible.width.isFinite, visible.height.isFinite,
              let storage = view.textStorage, storage.length > 0,
              let manager = view.layoutManager, let container = view.textContainer else { return false }
        let origin = view.textContainerOrigin
        let rect = visible.offsetBy(dx: -origin.x, dy: -origin.y)
        let range = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: container)
        guard range.location != NSNotFound, range.length > 0,
              range.location < manager.firstUnlaidGlyphIndex() else { return false }
        let end = min(NSMaxRange(range), manager.firstUnlaidGlyphIndex(), range.location + 64)
        for index in range.location..<end {
            let property = manager.propertyForGlyph(at: index)
            guard !property.contains(.null), !property.contains(.controlCharacter),
                  !property.contains(.elastic), !manager.notShownAttribute(forGlyphAt: index) else { continue }
            let characterIndex = manager.characterIndexForGlyph(at: index)
            guard characterIndex >= 0, characterIndex < storage.length,
                  storage.attribute(.attachment, at: characterIndex, effectiveRange: nil) == nil else { continue }
            if let scalar = UnicodeScalar(storage.mutableString.character(at: characterIndex)),
               scalar.value == 0xFFFC || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar) { continue }
            let glyph = manager.boundingRect(forGlyphRange: NSRange(location: index, length: 1), in: container)
            if !glyph.isEmpty && glyph.intersects(rect) { return true }
        }
        return false
    }
}

extension PathClickTextView {
    /// - Input: this row's immutable ticket and existing optional passive timer.
    /// - Output: none; binds only an accepted exact ticket, otherwise leaves it clear.
    /// - What: shared update-time binding after the same original pooled-view reset.
    /// - Dependencies: existing one-shot timer; the native draw gate stays unchanged.
    func bindProseTimingIfAccepted(ticket: PassiveVisibleProseOpeningTiming.RowTicket?,
                                   timing: PassiveVisibleProseOpeningTiming?) {
        if let ticket, let timing, timing.accepts(ticket) {
            proseTiming = timing
            proseTimingTicket = ticket
        }
    }

    /// - Input: existing mounted or pooled text view. - Output: none.
    /// - What: detach its weak timing observer and immutable reservation.
    /// - Dependencies: scene-local one-shot timing.
    package func clearProseTiming() {
        proseTimingTicket = nil
        proseTiming = nil
    }
}
