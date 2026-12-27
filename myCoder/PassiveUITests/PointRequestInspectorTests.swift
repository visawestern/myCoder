import Testing
import Foundation
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderUI

@Suite("Point request presentation and event ordering")
struct PointRequestInspectorTests {
    @Test("Every context control is localized and no second language is used for the English request")
    func translations() {
        for label in PointCopy.allCases {
            for language in AppLanguage.allCases {
                #expect(!label.localized(language).isEmpty)
            }
            #expect(label.localized(.english).range(of: "[А-Яа-я]", options: .regularExpression) == nil)
        }
        #expect(PointCopy.requestCard.localized(.english) == "Request context")
        #expect(PointCopy.requestCard.localized(.russian) == "Контекст запроса")
        #expect(PointCopy.assistantRow.localized(.english) == "Assistant row ID")
        #expect(PointCopy.journalIncomplete.localized(.english) == "File records may be incomplete for this request")
        #expect(PointCopy.usageUnknown.localized(.english) == "No usable provider usage recorded")
        #expect(Set(AppLanguage.allCases.map { PointCopy.usageUnknown.localized($0) }).count == AppLanguage.allCases.count)
    }

    @Test("Unsafe restored material labels and identifiers stay unknown rather than displaying a secret or wrong ID")
    func boundedRecordedLabels() {
        let id = "request-e\u{301}"
        #expect(PointRecordedDisplay.identifier(id, language: .english).utf8.elementsEqual(id.utf8))
        #expect(PointRecordedDisplay.identifier("  altered-id ", language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.identifier("password=fixture-only-marker", language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.materialLabel("password=fixture-only-marker", language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.materialLabel("Память проекта", language: .english) == "Project memory")
        #expect(PointRecordedDisplay.materialLabel(" /synthetic/foreign/private/Guide.swift ", language: .english) == "Guide.swift")
        #expect(PointRecordedDisplay.materialLabel("file:///synthetic/foreign/Guide.swift", language: .english) == "Guide.swift")
        #expect(PointRecordedDisplay.materialLabel("/", language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.materialLabel("/synthetic/..", language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.materialLabel("/synthetic/password=fixture-only-marker", language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.text("Synthetic source\npassword=fixture-only-marker\nChecked",
                                          language: .english) == "Synthetic source Checked")
        #expect(PointRecordedDisplay.text(nil, language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.text("   ", language: .english) == "Not recorded")
        #expect(PointRecordedDisplay.text("password=fixture-only-marker", language: .english) == "Not recorded")
    }

    @Test("Preparation labels distinguish a recorded local observation and generic omissions from dispatch or a material total")
    func preparationLabels() {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        #expect(PointRecordedDisplay.preparationTime(date, language: .english)
            == "Local preparation observation (UTC): 2001-01-01T00:00:00Z")
        #expect(PointRecordedDisplay.preparationTime(Date(timeIntervalSince1970: 253_402_300_800), language: .english)
            == "Local preparation observation (UTC): Not recorded")
        #expect(PointRecordedDisplay.preparationOmissions(3, language: .english)
            == "Recorded omissions during preparation (not total materials): 3")
        #expect(PointRecordedDisplay.preparationOmissions(0, language: .english) == nil)
        #expect(PointRecordedDisplay.preparationOmissions(-1, language: .english) == nil)
        #expect(PointCopy.preparationOmissions.localized(.russian)
            == "Пропуски, записанные при подготовке (не общее число материалов)")
    }

    @Test("A later observation never turns the statement or waiting period into verified work")
    func timelineAndEvidence() throws {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let chat = "test"
        let project = "/tmp/synthetic-ui"
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db)
        let generation = try #require(db.startupReadReceipt)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: project, workspaceRoot: project))
        bridge.createSession(id: chat, projectId: project, title: "Local", directory: project)
        let receipt = PointRequestSnapshot(requestID: "req1", userID: "u1", assistantID: "a1", mode: .orchestrator,
            recordedAt: t, sessionID: chat, projectRoot: project, prompt: "Change labels",
            materials: [], sources: [], omitted: 0)
        var info = MessageSendInfo(sentAt: t)
        info.pointRequest = receipt
        bridge.saveMessage(Message(id: "u1", role: .user, content: "Change labels", sendInfo: info), sessionId: chat)
        bridge.saveMessage(Message(id: "a1", role: .assistant, content: "Both passed", isFinished: true), sessionId: chat)
        let labels = try db.addPointNote(scope: scope, generation: generation, requestID: "req1",
                                         kind: .requirement, detail: "Labels")
        try db.addPointNote(scope: scope, generation: generation, requestID: "req1", kind: .requirement, detail: "Keys")
        try db.addPointNote(scope: scope, generation: generation, requestID: "req1", kind: .failed, detail: "Clipped",
                            reference: labels.id)
        try db.addPointNote(scope: scope, generation: generation, requestID: "req1", kind: .wait, detail: "Waiting for build")
        try db.addPointNote(scope: scope, generation: generation, requestID: "req1", kind: .observed,
                            detail: "QA window 2 · both labels readable", reference: labels.id)
        let details = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: receipt))
        let lines = PointTimeline.project(details).dated
        #expect(lines.compactMap(\.event?.kind) == [.request,.statement,.requirement,.requirement,.failed,.wait,.observed])
        #expect(lines.map(\.date) == lines.map(\.date).sorted())
        #expect(PointTaskReview.rows(details.events).map(\.evidence?.kind) == [.observed, nil])
        #expect(try db.pointEvents(scope: scope, generation: generation) == details.events)
    }

    @Test("Point request timestamps preserve the actual stored instant, including a submillisecond boundary")
    func precisePointTimestamps() {
        let t = Date(timeIntervalSinceReferenceDate: 0)
        #expect(PointTimeline.timestamp(t, language: .english) == "2001-01-01T00:00:00Z")
        #expect(PointTimeline.timestamp(t.addingTimeInterval(1.0 / 4096.0), language: .english)
            == "2001-01-01T00:00:00.000244140625Z")
        #expect(PointTimeline.timestamp(t.addingTimeInterval(-1.0 / 4096.0), language: .english)
            == "2000-12-31T23:59:59.999755859375Z")
        #expect(PointTimeline.timestamp(Date(timeIntervalSince1970: 253_402_300_800), language: .english)
            == "Not recorded")
    }

    @Test("Timeline headings retain the separate transport error and retry response")
    func transportHeadings() throws {
        let t = Date(timeIntervalSinceReferenceDate: 0)
        let preparation = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: t))
        let error = RecordedAPIAttempt(ordinal: 1, kind: .stream, startedAt: t,
            finishedAt: t.addingTimeInterval(1), outcome: .failed, reports: [])
        let retry = RecordedAPIAttempt(ordinal: 2, kind: .completion, startedAt: t.addingTimeInterval(1),
            finishedAt: t.addingTimeInterval(2), outcome: .response, reports: [])
        let preparations = try #require(RecordedLocalPreparationAttempts([preparation.recording([error, retry])]))
        let headings = PointTimeline.attemptHeadings(preparations, language: .english)
        #expect(headings[error.id] == "API attempts · #1.1 · SSE · Error · " + error.id.uuidString)
        #expect(headings[retry.id] == "API attempts · #1.2 · JSON · Response received · " + retry.id.uuidString)
        #expect(PointTimeline.attemptHeadings(nil, language: .english).isEmpty)
    }

    @Test("The displayed timeline retains undated files and distinguishes a submillisecond gap from zero")
    func literalTimelineGapsAndUndatedFiles() throws {
        let t = Date(timeIntervalSinceReferenceDate: 0)
        let near = t.addingTimeInterval(1.0 / 4096.0)
        let request = PointTaskEvent(requestID: "r", sourceID: "u", kind: .request,
            detail: "Review the files", occurredAt: t, recordedAt: t)
        let wait = PointTaskEvent(requestID: "r", sourceID: "local", kind: .wait,
            detail: "Waiting for a check", occurredAt: near, recordedAt: near)
        let decision = PointTaskEvent(requestID: "r", sourceID: "local", kind: .decision,
            detail: "Keep the evidence", occurredAt: near, recordedAt: near)
        let missing = PassiveRecordedFileJournal.Row(id: 1, operation: .edit,
            displayPath: "missing.swift", recordedUTC: nil, messageID: "a", sourceRole: .assistant)
        let dated = PassiveRecordedFileJournal.Row(id: 2, operation: .write,
            displayPath: "known.swift", recordedUTC: "2001-01-01T00:00:01Z", messageID: "a", sourceRole: .assistant)
        let malformed = PassiveRecordedFileJournal.Row(id: 3, operation: .append,
            displayPath: "invalid.swift", recordedUTC: "invalid date", messageID: "a", sourceRole: .assistant)
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: "chat",
            projectRoot: "/tmp/synthetic-gaps", workspaceRoot: "/tmp/synthetic-gaps"))
        let journal = PassiveRecordedFileJournal(scope: scope, generation: generation,
            rows: [missing, dated, malformed], hasEarlierRecords: false, hasOmittedPaths: false)

        let projection = PointTimeline.project(.init(events: [wait, request, decision], preparations: nil, files: journal))
        let datedIDs = [request.id.uuidString, wait.id.uuidString, decision.id.uuidString, "file-2"]
        #expect(projection.dated.map(\.id) == datedIDs)
        #expect(projection.undatedFiles == [missing, malformed])
        #expect(projection.interval(before: 0) == nil)
        #expect(projection.interval(before: 1) == "0.000244140625 s")
        #expect(projection.interval(before: 2) == "0.000 s")
        #expect(projection.interval(before: 3) == "0.999755859375 s")
        #expect(projection.interval(before: projection.dated.count) == nil)
    }
}
