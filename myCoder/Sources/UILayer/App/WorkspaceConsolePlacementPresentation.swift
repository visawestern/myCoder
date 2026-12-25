import Observation
import MyCoderCore

/// One mounted scene's passive right/bottom placement choice. The existing
/// saved preference seeds a new window; moving the console never relocates
/// an already mounted peer. Visibility and active chat ownership stay shared.
@MainActor
@Observable
package final class WorkspaceConsolePlacementPresentation {
    private var localPlacement: ConsolePlacement?

    package init() {}

    /// - Input: the existing saved application placement.
    /// - Output: the first local value only.
    /// - What: never writes settings or reseeds a previously mounted scene.
    /// - Dependencies: Observation.
    package func seed(_ persisted: ConsolePlacement) {
        if localPlacement == nil { localPlacement = persisted }
    }

    /// - Input: lazy existing preference fallback.
    /// - Output: this mounted scene's placement, or the original fallback.
    /// - What: seeded peers no longer observe another window's placement write.
    /// - Dependencies: local presentation state.
    package func resolved(persisted: @autoclosure () -> ConsolePlacement) -> ConsolePlacement {
        localPlacement ?? persisted()
    }

    /// - Input: explicit local move and the original preference write.
    /// - Output: one changed local placement plus unchanged existing persistence.
    /// - What: no visibility, selected-chat, console data or command mutation.
    /// - Dependencies: ConsolePlacement.toggled, caller's existing preference.
    package func move(persisted: @autoclosure () -> ConsolePlacement,
                      save: (ConsolePlacement) -> Void) {
        let next = resolved(persisted: persisted()).toggled
        localPlacement = next
        save(next)
    }

    /// - Input: slot, existing shared visibility, lazy placement and chat.
    /// - Output: actual selected chat only in this scene's visible slot.
    /// - What: preserves the original short-circuit; inactive slots never
    ///   observe the selected chat.
    /// - Dependencies: local placement and original shared visibility.
    package func sessionID(at slot: ConsolePlacement, visible: @autoclosure () -> Bool,
                           persisted: @autoclosure () -> ConsolePlacement,
                           selected: @autoclosure () -> String?) -> String? {
        guard visible(), resolved(persisted: persisted()) == slot else { return nil }
        return selected()
    }
}
