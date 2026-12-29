import Foundation

/// Display-only projection for a *typed* ordinary output continuation.
/// Never use it to mutate or deduplicate actual provider/human wire records.
/// H05 may use the same deterministic projection to compare rendered body
/// against the completed outputContinuation host event chain.
package enum OrdinaryOutputDisplayLogic {
    package struct Projection: Equatable, Sendable {
        package let display: String
        package let noProgress: Bool
    }

    /// - Input: aggregate already displayed, previous actual output fragment
    ///   and current fresh provider text (possibly a partial update).
    /// - Output: visible aggregate and byte-exact no-progress indication.
    /// - What: do not duplicate a provider's exact whole replay or replayed
    ///   prefix even beyond the old 500-character overlap. Replayed full
    ///   previous fragment plus real new suffix appends only the suffix.
    ///   Otherwise retain the existing bounded overlap display behavior.
    /// - Dependencies: exact UTF-8 prefix comparison and legacy stitch.
    package static func project(previousAggregate: String, previousRaw: String,
                                currentRaw: String) -> Projection {
        guard !previousRaw.isEmpty else {
            return .init(display: StreamContinuationLogic.stitch(existing: previousAggregate,
                continuation: currentRaw), noProgress: currentRaw.isEmpty)
        }
        let prior = previousRaw.utf8
        let fresh = currentRaw.utf8
        if prior.starts(with: fresh) {
            return .init(display: previousAggregate, noProgress: true)
        }
        if fresh.starts(with: prior) {
            // prior is an entire Unicode scalar sequence, so slicing at its exact
            // UTF-8 boundary never cuts a scalar in the new suffix.
            let newSuffix = String(decoding: fresh.dropFirst(prior.count), as: UTF8.self)
            return .init(display: previousAggregate + newSuffix, noProgress: false)
        }
        let display = StreamContinuationLogic.stitch(existing: previousAggregate, continuation: currentRaw)
        return .init(display: display, noProgress: display.utf8.elementsEqual(previousAggregate.utf8))
    }

    package struct State: Sendable {
        private var aggregate = ""
        private var previousRaw = ""
        package init() {}
        /// - Input: none.
        /// - Output: empty display state.
        /// - What: clear only the previous round's projected display, not wire rows.
        /// - Dependencies: State initializer.
        package mutating func reset() { self = .init() }

        /// - Input: fresh physical text and typed continuation flag.
        /// - Output: current visible text and exact no-progress result.
        /// - What: apply display-only projection without mutating prior state.
        /// - Dependencies: OrdinaryOutputDisplayLogic.project.
        package func project(_ raw: String, continuing: Bool) -> Projection {
            continuing ? OrdinaryOutputDisplayLogic.project(previousAggregate: aggregate,
                previousRaw: previousRaw, currentRaw: raw) : .init(display: raw, noProgress: raw.isEmpty)
        }

        /// - Input: actual latest fragment and typed continuation flag.
        /// - Output: next display snapshot.
        /// - What: preserve raw fragment independently from projected aggregate.
        /// - Dependencies: project.
        package mutating func remember(_ raw: String, continuing: Bool) {
            aggregate = project(raw, continuing: continuing).display
            // The true provider fragment is never altered by display projection.
            previousRaw = raw
        }
    }
}
