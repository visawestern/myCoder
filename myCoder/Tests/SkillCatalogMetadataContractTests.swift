import Foundation
import Testing
import MyCoderStorage
@testable import MyCoderUI

@Suite("Read-only skill metadata contract")
struct SkillCatalogMetadataContractTests {
    @Test("Document schema version and date are not skill version or provenance")
    func separatesDocumentMetadataFromDeclaredCardFields() throws {
        let fixture = Data("""
        {
          "version": 7,
          "updatedAt": "2026-04-05",
          "skills": [
            {
              "id": "local-example", "name": "Local example",
              "description": "A fictional card", "category": "Examples",
              "version": "guide-2", "sourceRepo": "example-local-kit"
            },
            {
              "id": "upstream-example", "name": "Upstream example",
              "description": "A fictional card", "category": "Examples",
              "version": "3.2.1-rc.1", "sourceRepo": "example/reference"
            },
            {
              "id": "unspecified-example", "name": "Unspecified example",
              "description": "A fictional card", "category": "Examples",
              "sourceRepo": null
            }
          ],
          "mcpServers": []
        }
        """.utf8)
        let catalog = try AgentResourceCatalog.load(from: fixture)
        #expect(catalog.version == 7)
        #expect(catalog.updatedAt == "2026-04-05")
        try #require(catalog.skills.count == 3)

        let local = SkillCatalogManualBrowseLogic.provenance(for: catalog.skills[0])
        #expect(local.version == "guide-2")
        #expect(local.declaredSource == "example-local-kit")

        let upstream = SkillCatalogManualBrowseLogic.provenance(for: catalog.skills[1])
        #expect(upstream.version == "3.2.1-rc.1")
        #expect(upstream.declaredSource == "example/reference")

        let unknown = SkillCatalogManualBrowseLogic.provenance(for: catalog.skills[2])
        #expect(unknown.version == nil)
        #expect(unknown.declaredSource == nil)
    }

    @Test("Optional card metadata still rejects malformed JSON field types",
          arguments: ["version", "sourceRepo", "updatedAt"])
    func rejectsMalformedMetadataTypes(field: String) throws {
        var card: [String: Any] = [
            "id": "fixture", "name": "Fixture",
            "description": "A fictional card", "category": "Examples"
        ]
        if field == "version" { card[field] = 12 }
        if field == "sourceRepo" { card[field] = ["example", "reference"] }
        let date: Any = field == "updatedAt" ? 20260405 : "2026-04-05"
        let fixture = try JSONSerialization.data(withJSONObject: [
            "version": 7, "updatedAt": date, "skills": [card], "mcpServers": []
        ])
        do {
            _ = try AgentResourceCatalog.load(from: fixture)
            Issue.record("Unexpectedly decoded malformed metadata field: \(field)")
        } catch DecodingError.typeMismatch(_, let context) {
            #expect(context.codingPath.last?.stringValue == field)
            #expect(context.codingPath.first?.stringValue == (field == "updatedAt" ? "updatedAt" : "skills"))
        }
    }
}
