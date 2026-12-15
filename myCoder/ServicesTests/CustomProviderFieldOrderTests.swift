import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Directive 2026-11-14: the API-key pool is visible above the collapsed
/// tool-calling / ACP / quota sections of a custom provider.
@Suite("Custom provider settings order")
struct CustomProviderFieldOrderTests {

    @Test("pool is rendered before every spoiler section")
    func poolBeforeSpoilers() throws {
        #expect(CustomProviderFieldOrder.poolPrecedesSpoilers())
        #expect(CustomProviderFieldOrder.sections == [
            .endpoint, .apiKeyPool, .toolCalling, .acp, .quotas
        ])
        let pool = try #require(CustomProviderFieldOrder.index(of: .apiKeyPool))
        for section in [CustomProviderFieldOrder.Section.toolCalling, .acp, .quotas] {
            let index = try #require(CustomProviderFieldOrder.index(of: section))
            #expect(pool < index)
        }
    }
}
