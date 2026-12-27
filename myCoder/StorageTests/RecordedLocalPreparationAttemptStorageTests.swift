import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage

@MainActor
@Suite("Recorded assistant preparation persistence")
struct RecordedLocalPreparationAttemptStorageTests {
    @Test("Existing assistant row retains separately observed local preparations, not another chat")
    func storedPreparations() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic-local-preparation"
        let chat = "local-preparation-chat", other = "other-local-preparation"
        try db.insertProject(id: root, name: "Fixture", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Fixture", directory: root)
        try db.insertSession(id: other, projectId: root, title: "Other", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let first = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial,
            observedAt: Date(timeIntervalSinceReferenceDate: 1.25)))
        let second = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry,
            observedAt: Date(timeIntervalSinceReferenceDate: 2.5)))
        let initial = try #require(RecordedLocalPreparationAttempts([first]))
        var row = Message(id: "answer", role: .assistant, content: "Fixture",
            recordedLocalPreparationAttempts: initial)
        let savedInitial = bridge.saveMessageReportingFailure(row, sessionId: chat)
        try #require(savedInitial)
        row.beginRetry(isStreaming: true)
        row.recordedLocalPreparationAttempts = initial.appending(second)
        row.content = "Observed answer"
        row.isFinished = true
        row.setStreaming(false)
        let savedSecond = bridge.saveMessageReportingFailure(row, sessionId: chat)
        try #require(savedSecond)
        let legacy = Message(id: "old-answer", role: .assistant, content: "Old")
        let savedLegacy = bridge.saveMessageReportingFailure(legacy, sessionId: other)
        try #require(savedLegacy)

        let full = bridge.loadMessagesFull(sessionId: chat)
        let lite = bridge.loadMessages(sessionId: chat)
        let tail = bridge.loadPassiveOpeningTail(sessionId: chat, take: 1).messages
        for messages in [full, lite, tail] {
            #expect(messages.count == 1)
            let restored = try #require(messages.first)
            #expect(restored.id == "answer" && restored.content == "Observed answer")
            #expect(restored.recordedLocalPreparationAttempts?.observations == [first, second])
            #expect(restored.sendInfo == nil)
        }
        let old = try #require(bridge.loadMessages(sessionId: other).first)
        #expect(old.id == "old-answer" && old.recordedLocalPreparationAttempts == nil)
    }

    @Test("Interrupted recovery retains observations; malformed optional list preserves older fields")
    func damagedObservationDoesNotEraseMetadata() throws {
        let third = try #require(RecordedLocalPreparationAttempt(ordinal: 3, kind: .busyRetry,
            observedAt: Date(timeIntervalSinceReferenceDate: 5)))
        let onlyObserved = try #require(RecordedLocalPreparationAttempts([third]))
        let source = MessageSendInfo(modelID: "fixture", sentAt: Date(timeIntervalSinceReferenceDate: 4))
        let original = try #require(MessageMetadataCodec.encode(sendInfo: source, contextSummary: "Stored",
            recordedLocalPreparationAttempts: onlyObserved))
        let recovered = try MessageMetadataCodec.encodeInterruptedRecovery(original)
        let decoded = MessageMetadataCodec.decode(recovered)
        #expect(decoded.wasInterrupted && decoded.sendInfo == source && decoded.contextSummary == "Stored")
        #expect(decoded.recordedLocalPreparationAttempts?.observations == [third])

        let oldFields = #""sendInfo":{"modelID":"fixture","tools":[],"sentAt":4},"contextSummary":"Stored","wasInterrupted":true"#
        let malformed = [
            "",
            #","recordedLocalPreparationAttempts":null"#,
            #","recordedLocalPreparationAttempts":[] "#,
            #","recordedLocalPreparationAttempts":{"ordinal":1}"#,
            #","recordedLocalPreparationAttempts":[{"ordinal":1,"kind":"busyRetry","observedAt":5}]"#,
            #","recordedLocalPreparationAttempts":[{"ordinal":2,"kind":"busyRetry","observedAt":5},{"ordinal":2,"kind":"busyRetry","observedAt":6}]"#
        ]
        for addition in malformed {
            let old = MessageMetadataCodec.decode("{" + oldFields + addition + "}")
            #expect(old.wasInterrupted && old.sendInfo == source && old.contextSummary == "Stored")
            #expect(old.recordedLocalPreparationAttempts == nil)
        }

        // The newly named optional field was formerly just an unknown key.
        // A valid literal bare historic sendInfo must retain its old meaning.
        let bareFields = #""modelID":"fixture","tools":[],"sentAt":4"#
        for addition in [
            #","recordedLocalPreparationAttempts":"malformed""#,
            #","recordedLocalPreparationAttempts":[{"ordinal":3,"kind":"busyRetry","observedAt":5}]"#
        ] {
            let bare = MessageMetadataCodec.decode("{" + bareFields + addition + "}")
            #expect(bare.sendInfo == source)
            #expect(bare.recordedLocalPreparationAttempts == nil)
        }
    }
}
