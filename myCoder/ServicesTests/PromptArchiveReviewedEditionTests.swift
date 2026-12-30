import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices

@Suite("Reviewed archive exact body and provenance boundary")
struct PromptArchiveReviewedEditionTests {
    private let allowedID = "system-prompt-act-when-ready"
    private let excludedID = "system-prompt-communication-style"
    private let hostile = "SYNTHETIC_UNREVIEWED_ARCHIVE_AUTHORITY"

    @Test("Only allowed IDs are queried, and changing same-ID body/header/version never becomes system guidance")
    func pinnedActualReadAndRender() throws {
        let archive = try PromptArchiveBundle.load()
        let approved = try #require(archive.fragments.first { $0.id == allowedID })
        let excluded = try #require(archive.fragments.first { $0.id == excludedID })
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        func insert(_ fragment: PromptFragment) throws {
            try sql.run("""
                INSERT INTO prompt_fragment
                (id,file,category,topic,name,description,cc_version,body,byte_size,is_template)
                VALUES (?,?,?,?,?,?,?,?,?,?)
                """, fragment.id, fragment.file, fragment.category, fragment.topic, fragment.name, fragment.description,
                fragment.ccVersion, fragment.body, Int64(fragment.bytes), Int64(fragment.isTemplate ? 1 : 0))
        }
        try insert(approved)
        try insert(excluded)
        let verdict = HarnessDecision(intent: .other, profile: .full, modules: [.analysis], instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: "synthetic", isGeneral: false, tools: [.readFile])
        let trace = Mutex<[String]>([])
        sql.trace { statement in trace.withLock { $0.append(statement) } }
        defer { sql.trace(nil) }
        func resolve() throws -> PromptArchiveSelector.Selection {
            try PromptArchiveSelector.resolve(decision: verdict, message: "Fixture", isContinuation: false,
                isGoalTurn: false, plannerPicks: [allowedID, excludedID], db: sql)
        }
        let real = try resolve()
        #expect(real.fragments.map(\.id) == [allowedID] && real.omitted.contains(excludedID))
        #expect(real.fragments.first?.body.utf8.elementsEqual(approved.body.utf8) == true)
        let statement = trace.withLock { $0.joined(separator: "\n") }
        #expect(statement.contains(allowedID) && !statement.contains(excludedID))
        let rendered = PromptArchiveSelector.render(real)
        #expect(rendered.contains(approved.body.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(rendered.contains("Claude Code " + approved.ccVersion))
        try sql.run("UPDATE prompt_fragment SET body=? WHERE id=?", hostile, allowedID)
        let altered = try resolve()
        #expect(altered.fragments.isEmpty && altered.omitted.contains(allowedID))
        #expect(PromptArchiveSelector.render(altered).isEmpty)
        try sql.run("UPDATE prompt_fragment SET body=?,name=? WHERE id=?", approved.body, hostile, allowedID)
        #expect(try resolve().fragments.isEmpty)
        try sql.run("UPDATE prompt_fragment SET name=?,cc_version=? WHERE id=?", approved.name, "fake-version", allowedID)
        #expect(try resolve().fragments.isEmpty)
        // A caller cannot bypass pins by handing TurnDelivery a forged Selection.
        let fake = PromptFragment(id: approved.id, file: approved.file, category: approved.category,
            topic: approved.topic, name: approved.name, description: approved.description, ccVersion: approved.ccVersion,
            meta: approved.meta, sha256: approved.sha256, body: hostile)
        let supplied = PromptArchiveSelector.Selection(fragments: [fake], reasons: [allowedID: "forged"], omitted: [])
        #expect(PromptArchiveSelector.render(supplied).isEmpty)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let instruction = TurnDelivery.build(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "fixture"),
            userRules: "Fixture owner", projectRoot: "", isProject: false, agentMode: .compose,
            homeDirectory: home, message: "Fixture", archive: .selection(supplied), contextMode: .normal)
        #expect(!instruction.text.contains(hostile))
        #expect(!instruction.blocks.contains { $0.title == "Reference guidance" })
        try sql.run("UPDATE prompt_fragment SET cc_version=?,body=? WHERE id=?", approved.ccVersion,
            String(repeating: "x", count: PromptArchiveReview.maxFragmentBytes + 1), allowedID)
        let oversized = try PromptArchiveStore.fragments(ids: [allowedID], from: sql,
            maximumBodyBytes: PromptArchiveReview.maxFragmentBytes)
        #expect(oversized.isEmpty)
        #expect(try resolve().fragments.isEmpty)
    }
}
