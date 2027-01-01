import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

/// The actual Services delivery layer must use an approved archive selection
/// and must omit the whole reference block when the archive is disabled.
@Suite("Архив промптов — интеграция TurnDelivery")
struct PromptArchiveTurnDeliveryIntegrationTests {

    private func allAllowed() throws -> [String: PromptFragment] {
        let snapshot = try PromptArchiveBundle.load()
        return Dictionary(uniqueKeysWithValues: snapshot.fragments.filter { PromptArchiveReview.isAllowed(id: $0.id) }
            .map { ($0.id, $0) })
    }

    @Test("TurnDelivery: блок архива появляется с готовым выбором и отсутствует при disabled")
    func turnDeliveryInjectsArchiveBlock() throws {
        let plannerPick = PromptArchiveReview.allowedIDsOrdered[0]
        let allowed = try allAllowed()
        let fragment = try #require(allowed[plannerPick])
        // The integration still builds both real Services instructions. Its MCP
        // home is explicit and its non-repository project path is guaranteed absent
        // under the same test-owned scratch; no working project or account is read.
        let home = try TestDatabaseScratch.directory("prompt-archive-delivery")
        defer { TestDatabaseScratch.cleanup(home) }
        let projectRoot = home.appendingPathComponent("absent-project", isDirectory: true).path
        try #require(!FileManager.default.fileExists(atPath: projectRoot))
        let selection = PromptArchiveSelector.Selection(
            fragments: [fragment], reasons: [plannerPick: "test"], omitted: [])
        let withArchive = TurnDelivery.build(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "m"),
            userRules: "", projectRoot: projectRoot, isProject: true,
            agentMode: .build, homeDirectory: home, message: "почини тесты",
            archive: .selection(selection))
        #expect(withArchive.text.contains(fragment.body.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(withArchive.blocks.contains { $0.title == "Reference guidance" })

        let without = TurnDelivery.build(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "m"),
            userRules: "", projectRoot: projectRoot, isProject: true,
            agentMode: .build, homeDirectory: home, message: "почини тесты",
            archive: .disabled)
        #expect(!without.blocks.contains { $0.title == "Reference guidance" })
    }
}
