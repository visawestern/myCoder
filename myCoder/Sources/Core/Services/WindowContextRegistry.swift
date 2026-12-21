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
        var suspended = false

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

    /// - Input: the registration being closed.
    /// - Output: whether the exact current live mount was suspended.
    /// - What: hides the owner from dispatch while retaining a weak receipt for a possible reopen.
    /// - Dependencies: Entry.generation, Entry.suspended.
    package func suspendForReopen(_ lease: Lease) -> Bool {
        guard let entry = entries[lease.windowID], entry.generation == lease.generation,
              entry.window != nil, entry.context != nil, !entry.suspended else { return false }
        entry.suspended = true
        return true
    }

    /// - Input: that same suspended receipt, native window and owning context.
    /// - Output: a fresh lease only if no replacement invalidated the receipt.
    /// - What: never restores an old mount after a newer one appeared and left.
    /// - Dependencies: Entry.generation, register.
    package func resumeAfterClose(_ receipt: Lease, window: Window, state: Context) -> Lease? {
        guard let entry = entries[receipt.windowID], entry.generation == receipt.generation,
              entry.suspended, entry.window === window, entry.context === state else { return nil }
        return register(window: window, state: state)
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
        return entry.suspended ? nil : state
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
            if !entry.suspended, seen.insert(ObjectIdentifier(context)).inserted {
                result.append(context)
            }
        }
        for id in expired {
            entries.removeValue(forKey: id)
        }
        return result
    }
}
