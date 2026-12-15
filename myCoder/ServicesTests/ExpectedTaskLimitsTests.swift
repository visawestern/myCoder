import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("ExpectedTask limits")
struct ExpectedTaskLimitsTests {

    @Test("unset settings resolve to the documented defaults")
    func defaults() {
        #expect(ExpectedTaskLimits.resolved(
            maxParallel: nil, maxPerChat: nil, verifyRequired: nil) == .default)
    }

    @Test("values are clamped to the supported ranges")
    func clamps() {
        #expect(ExpectedTaskLimits.resolved(
            maxParallel: 0, maxPerChat: 0, verifyRequired: true).maxParallel == 1)
        #expect(ExpectedTaskLimits.resolved(
            maxParallel: 99, maxPerChat: 9999, verifyRequired: true).maxParallel == 5)
        #expect(ExpectedTaskLimits.resolved(
            maxParallel: 99, maxPerChat: 9999, verifyRequired: true).maxPerChat == 50)
    }

    @Test("explicit values pass through")
    func explicit() {
        let limits = ExpectedTaskLimits.resolved(
            maxParallel: 2, maxPerChat: 4, verifyRequired: false)
        #expect(limits == ExpectedTaskLimits(maxParallel: 2, maxPerChat: 4, verifyRequired: false))
    }
}
