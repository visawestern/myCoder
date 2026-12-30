import Foundation
import Testing
import MyCoderCore
@testable import MyCoderUI

@MainActor
@Suite("Point draft reference checkbox identity")
struct PointGuideDraftPreferenceTests {
    @Test("Metadata-only is explicit, editorial retains existing default, and draft text/visit changes revoke choice")
    func exactDraft() {
        let visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let session = Data("synthetic-chat".utf8)
        func draft(_ text: String, sessionID: Data? = nil, mode: ContextMode = .pointContext,
                   backend: WorkspaceSceneBackendVisit? = nil, editorial: Bool = false) -> PointGuideDraft {
            .init(visit: backend ?? visit, sessionID: sessionID ?? session, stack: editorial ? "SwiftUI" : nil,
                  hasApprovedTopic: editorial, promptDigest: PointRequestSnapshot.digest(text),
                  mode: mode, agentMode: .build)
        }
        let original = draft("Fix cursor pagination")
        #expect(!original.includes(override: nil))
        let override = original.preferenceOverride(included: true)
        #expect(original.includes(override: override))
        #expect(original.preferenceOverride(included: false) == nil)
        #expect(!draft("Fix socket timeout").includes(override: override))
        #expect(!draft("Fix cursor pagination", sessionID: Data("foreign".utf8)).includes(override: override))
        #expect(!draft("Fix cursor pagination", mode: .orchestrator).includes(override: override))
        #expect(!draft("Fix cursor pagination", backend: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1))
            .includes(override: override))
        let single = PointGuideDraft.offersEditorial(matchedTopic: true, routing: .single)
        let routed = PointGuideDraft.offersEditorial(matchedTopic: true, routing: .perRole)
        #expect(single && !routed)
        #expect(!PointGuideDraft.offersEditorial(matchedTopic: false, routing: .single))
        let editorial = draft("Check SwiftUI wrapping", editorial: single)
        let routedMetadata = draft("Check SwiftUI wrapping", editorial: routed)
        #expect(editorial.label == .useGuide && routedMetadata.label == .relatedGuides)
        #expect(routedMetadata.label.localized(.english) == "Related guides")
        #expect(routedMetadata.label.localized(.russian) == "Подходящие руководства")
        #expect(!routedMetadata.includes(override: nil))
        #expect(routedMetadata.includes(override: routedMetadata.preferenceOverride(included: true)))
        #expect(!routedMetadata.includes(override: editorial.preferenceOverride(included: false)))
        #expect(editorial.includes(override: nil))
        #expect(!editorial.includes(override: editorial.preferenceOverride(included: false)))
        #expect(editorial.preferenceOverride(included: true) == nil)
    }
}
