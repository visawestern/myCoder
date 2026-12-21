import Foundation

/// Per-process wiring owns one registry instance. The registry itself does not
/// own any window or its context, so retaining a registration cannot keep a
/// closed window or its tasks alive.
@MainActor
package final class WindowContextRegistry<Window: AnyObject, Context: AnyObject> {
    package struct Lease: Equatable, Sendable {
        fileprivate let windowID: ObjectIdentifier
        fileprivate let generation: UUID
    }

    private final class Entry {
        weak var window: Window?
        weak var context: Context?
        let generation: UUID

        /// - Input: one window, its context, and the current lease token.
        /// - Output: weak association.
        /// - What: retains identity and generation without retaining the owner.
        /// - Dependencies: weak references.
        init(window: Window, context: Context, generation: UUID) {
            self.window = window
            self.context = context
            self.generation = generation
        }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    package init() {}

    /// - Input: a window and the context mounted in it.
    /// - Output: a lease for this particular registration.
    /// - What: replaces any previous lease for the same native window.
    /// - Dependencies: ObjectIdentifier, UUID.
    package func register(window: Window, state: Context) -> Lease {
        let id = ObjectIdentifier(window)
        let generation = UUID()
        entries[id] = Entry(window: window, context: state, generation: generation)
        return Lease(windowID: id, generation: generation)
    }

    /// - Input: a lease from a window mount.
    /// - Output: true if this exact registration was removed.
    /// - What: detaches that mount only; stale teardown cannot detach a replacement.
    /// - Dependencies: entries.
    @discardableResult
    package func unregister(_ lease: Lease) -> Bool {
        guard entries[lease.windowID]?.generation == lease.generation else { return false }
        entries.removeValue(forKey: lease.windowID)
        return true
    }

    /// - Input: the window selected by the caller at command dispatch.
    /// - Output: its live context, or nil for no window or an unregistered window.
    /// - What: resolves an exact native identity without a last-window fallback.
    /// - Dependencies: ObjectIdentifier, entries.
    package func state(for window: Window?) -> Context? {
        guard let window else { return nil }
        let id = ObjectIdentifier(window)
        guard let entry = entries[id], entry.window === window, let state = entry.context else {
            entries.removeValue(forKey: id)
            return nil
        }
        return state
    }

    /// - Input: none.
    /// - Output: distinct live contexts; list order is unspecified.
    /// - What: returns one context per mounted owner and drops stale associations.
    /// - Dependencies: ObjectIdentifier, entries.
    package func liveStates() -> [Context] {
        var expired: [ObjectIdentifier] = []
        var seen = Set<ObjectIdentifier>()
        var result: [Context] = []
        for (id, entry) in entries {
            guard entry.window != nil, let context = entry.context else {
                expired.append(id)
                continue
            }
            if seen.insert(ObjectIdentifier(context)).inserted {
                result.append(context)
            }
        }
        for id in expired {
            entries.removeValue(forKey: id)
        }
        return result
    }
}
