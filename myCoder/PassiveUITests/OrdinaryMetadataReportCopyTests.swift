import Foundation
import SQLite3
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Ordinary locally prepared guide provenance disclosure")
struct OrdinaryMetadataReportCopyTests {
    @Test("Exact real catalogue metadata displays source digest and matched terms without imported body or model claim")
    func actualMetadataOnlyReport() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        let generation = try #require(db.startupReadReceipt)
        let body = Data("SYNTHETIC_UNTRUSTED_GUIDE_BODY_NOT_FOR_REPORT".utf8)
        let digest = VersionedSkillCatalogIdentity.digest(body)
        _ = try db.importReviewedSkillEditions([.init(guideID: "swift-cursor", versionLabel: "v1",
            sourceOrigin: "github:synthetic/reference", sourceLocator: "swift-cursor.md",
            sourceRevision: "fixture-r1", licenseID: "MIT", licenseNotice: "Synthetic notice",
            name: "Cursor pagination", summary: "Cursor pagination", category: "synthetic",
            tags: ["Cursor pagination"], stack: ["Swift"], declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: body, expectedSHA256: digest), head: .ifAbsent)],
            expectedGeneration: generation)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        let authorizer = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table), field = column.map { String(cString: $0) }
            if name == "versioned_skill_body" && field == "markdown_utf8" { return SQLITE_DENY }
            if ["personal_skill_note", "versioned_skill_reference_note", "versioned_skill_reference_head"].contains(name) {
                return SQLITE_DENY
            }
            return SQLITE_OK
        }, nil)
        try #require(authorizer == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        let query = try #require(VersionedSkillTaskRelevanceQuery(taskText: "Fix Swift cursor pagination", stack: "Swift", limit: 5))
        let rawPage = try db.searchVersionedSkillsForTask(query, expectedGeneration: generation)
        let page = try #require(rawPage)
        let rows = TaskGuidanceMetadataShortlist.suggestions(page: page, query: query)
        try #require(rows.count == 1)
        let english = OrdinaryMetadataReportCopy.entry(rows, language: .english)
        #expect(english.title == "Prepared local guide suggestions")
        #expect(english.processing == "Metadata only; not sent to the model")
        #expect(english.request == "Swift" && english.key == "ordinary-local-guide-metadata")
        let expected = "swift-cursor@v1 · github:synthetic/reference/swift-cursor.md · fixture-r1\nSHA-256 · "
            + digest + "\ncursor, pagination"
        #expect(english.result.utf8.elementsEqual(expected.utf8))
        #expect(!english.result.contains("SYNTHETIC_UNTRUSTED_GUIDE_BODY_NOT_FOR_REPORT"))
        let russian = OrdinaryMetadataReportCopy.entry(rows, language: .russian)
        #expect(russian.title == "Локальные рекомендации при подготовке")
        #expect(russian.processing == "Только метаданные; не отправлены модели")
        #expect(russian.result.utf8.elementsEqual(english.result.utf8))
        let report = ContextAssemblyReport(entries: [english], summary: "Synthetic local context")
        var parts: [MessagePartContent] = [.text("Existing answer")]
        MessageResponseMergeLogic.upsertContextAssemblyPart(&parts, report: report)
        guard case .contextAssembly(let stored)? = parts.first else {
            Issue.record("Actual report presentation did not retain provenance")
            return
        }
        #expect(stored == report && parts.count == 2)
        #expect(sql.totalChanges == writes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("All available interface languages have distinct local status copy")
    func localeCoverage() {
        let labels = AppLanguage.allCases.map(OrdinaryMetadataReportLabels.localized)
        #expect(labels.count == 10)
        #expect(Set(labels.map { $0.title }).count == labels.count)
        #expect(Set(labels.map { $0.notSent }).count == labels.count)
        #expect(labels.allSatisfy { !$0.title.isEmpty && !$0.notSent.isEmpty })
    }
}
