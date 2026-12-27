import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage

@MainActor
@Suite("Saved user-message collection facts")
struct RecordedContextCollectionStorageTests {
    @Test("Exact owned SQLite row and metadata-only tail retain known mode, branch and UTC; old rows remain unknown")
    func readStoredCollectionFact() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic-collection-fact"
        let chat = "collection-chat"
        let other = "other-collection-chat"
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root)
        try db.insertSession(id: other, projectId: root, title: "Other", directory: root)
        let time = Date(timeIntervalSinceReferenceDate: 10.25)
        let plain = MessageSendInfo(modelID: "fixture", providerID: "fixture", sentAt: time)
        // Bare historical metadata with the field genuinely absent.
        let old = try #require(MessageMetadataCodec.encodeLegacySendInfoOnly(plain))
        try db.insertMessage(id: "old-request", sessionId: chat, role: "user",
                             content: "Synthetic", metadata: old)

        var point = plain
        point.recordedContextCollection = .init(mode: .pointContext, enteredPointCollection: true, observedAt: time)
        let pointJSON = try #require(MessageMetadataCodec.encode(sendInfo: point, contextSummary: nil))
        try db.insertMessage(id: "point-request", sessionId: chat, role: "user",
                             content: "Synthetic", metadata: pointJSON)

        var skipped = plain
        skipped.recordedContextCollection = .init(mode: .orchestrator, enteredPointCollection: false, observedAt: time)
        let skippedJSON = try #require(MessageMetadataCodec.encode(sendInfo: skipped, contextSummary: "Synthetic skip"))
        try db.insertMessage(id: "other-request", sessionId: other, role: "user",
                             content: "Synthetic other", metadata: skippedJSON)

        let rows = try db.getMessagesBySession(sessionId: chat)
        let tail = try db.getMessageTail(sessionId: chat, take: 2)
        for received in [rows, tail] {
            #expect(Set(received.map(\.id)) == ["old-request", "point-request"])
            #expect(received.allSatisfy { $0.sessionId.utf8.elementsEqual(chat.utf8) })
            let oldRow = try #require(received.first(where: { $0.id == "old-request" }))
            let pointRow = try #require(received.first(where: { $0.id == "point-request" }))
            #expect(MessageMetadataCodec.decode(oldRow.metadata).sendInfo == plain)
            #expect(MessageMetadataCodec.decode(oldRow.metadata).sendInfo?.recordedContextCollection == nil)
            #expect(MessageMetadataCodec.decode(pointRow.metadata).sendInfo == point)
        }
        let otherRows = try db.getMessagesBySession(sessionId: other)
        let otherRow = try #require(otherRows.first)
        #expect(otherRows.count == 1 && otherRow.id == "other-request")
        let decoded = MessageMetadataCodec.decode(otherRow.metadata)
        #expect(decoded.sendInfo == skipped && decoded.contextSummary == "Synthetic skip")
        #expect(decoded.sendInfo?.recordedContextCollection?.enteredPointCollection == false)
    }

    @Test("Absent or malformed additive observation never removes older send metadata or stored summary")
    func malformedObservationStaysUnknown() throws {
        // Literal historical values independent of the current encoder.
        let fields = #""modelID":"fixture","providerID":"old-provider","temperature":0.5,"topP":0.9,"maxTokens":50,"systemPrompt":"Synthetic","variant":"v1","tools":["fixture-tool"],"sentAt":12.25"#
        let expected = MessageSendInfo(modelID: "fixture", providerID: "old-provider", temperature: 0.5,
            topP: 0.9, maxTokens: 50, systemPrompt: "Synthetic", variant: "v1", tools: ["fixture-tool"],
            sentAt: Date(timeIntervalSinceReferenceDate: 12.25))
        let extras = [
            "",
            #","recordedContextCollection":null"#,
            #","recordedContextCollection":"wrong-shape""#,
            #","recordedContextCollection":{"modeRaw":"normal","enteredPointCollection":"yes","observedAt":12.25}"#,
            #","recordedContextCollection":{"modeRaw":"normal","enteredPointCollection":false,"observedAt":"unknown"}"#,
            #","recordedContextCollection":{"modeRaw":"normal"}"#
        ]
        for extra in extras {
            let bare = "{" + fields + extra + "}"
            let wrapped = #"{"contextSummary":"Stored summary","wasInterrupted":true,"sendInfo":"# + bare + "}"
            let direct = try JSONDecoder().decode(MessageSendInfo.self, from: Data(bare.utf8))
            #expect(direct == expected)
            let older = MessageMetadataCodec.decode(bare)
            #expect(older.sendInfo == expected && older.contextSummary == nil && !older.wasInterrupted)
            let newer = MessageMetadataCodec.decode(wrapped)
            #expect(newer.sendInfo == expected)
            #expect(newer.sendInfo?.recordedContextCollection == nil)
            #expect(newer.contextSummary == "Stored summary" && newer.wasInterrupted)
        }
    }
}
