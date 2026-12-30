import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage

/// `contextSummary` used to live only in memory: after a session reload the
/// honest reason for a missing pack was gone, so a message with no compiled
/// part showed no context button at all. The metadata column now carries both
/// the send info and the summary, while old rows with a bare `MessageSendInfo`
/// JSON keep loading unchanged.
@MainActor
@Suite("Метаданные сообщения: sendInfo + contextSummary")
struct MessageMetadataCodecTests {

    private func sendInfo() -> MessageSendInfo {
        MessageSendInfo(
            modelID: "beam",
            providerID: "local",
            temperature: 0.4,
            topP: 0.9,
            maxTokens: 2048,
            systemPrompt: "rules",
            variant: "high",
            tools: ["read_file"],
            sentAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @Test("Only an interrupted exact provider waiting lookalike has a durable receipt")
    func interruptedProviderWaitingBodyReceipt() throws {
        let phrase = "Waiting for Synthetic to respond…"
        #expect(MessageMetadataCodec.encode(sendInfo: nil, contextSummary: nil,
            directWaitingProviderText: phrase) == nil)
        let encoded = try #require(MessageMetadataCodec.encode(sendInfo: nil, contextSummary: "known",
            wasInterrupted: true, directWaitingProviderText: phrase))
        let decoded = MessageMetadataCodec.decode(encoded)
        #expect(decoded.directWaitingProviderText == phrase && decoded.wasInterrupted)
        #expect(decoded.contextSummary == "known")
        let wrongType = MessageMetadataCodec.decode(#"{"wasInterrupted":true,"directWaitingProviderText":[1],"contextSummary":"known"}"#)
        #expect(wrongType.wasInterrupted && wrongType.directWaitingProviderText == nil && wrongType.contextSummary == "known")
        let unmarked = MessageMetadataCodec.decode(#"{"wasInterrupted":false,"directWaitingProviderText":"Waiting for Synthetic to respond…"}"#)
        #expect(!unmarked.wasInterrupted && unmarked.directWaitingProviderText == nil)
        let mismatch = Message(role: .assistant, content: "different body", isFinished: true,
            wasInterrupted: true, directWaitingProviderText: decoded.directWaitingProviderText)
        #expect(mismatch.directWaitingProviderText == nil)
        let foreign = Message(role: .user, content: phrase, isFinished: true,
            wasInterrupted: true, directWaitingProviderText: decoded.directWaitingProviderText)
        #expect(foreign.directWaitingProviderText == nil)
        var owned = Message(role: .assistant, content: phrase, isFinished: true,
            wasInterrupted: true, directWaitingProviderText: decoded.directWaitingProviderText)
        #expect(owned.directWaitingProviderText == phrase)
        owned.beginRetry(isStreaming: true)
        #expect(owned.directWaitingProviderText == nil)
    }

    @Test("sendInfo и причина отсутствия пакета переживают кодирование")
    func roundTripsBothValues() throws {
        let info = sendInfo()
        let json = try #require(MessageMetadataCodec.encode(
            sendInfo: info,
            contextSummary: "Чат без проекта — контекста нет."
        ))
        let decoded = MessageMetadataCodec.decode(json)
        #expect(decoded.sendInfo == info)
        #expect(decoded.contextSummary == "Чат без проекта — контекста нет.")
    }

    @Test("Stored SQLite metadata retains timestamp-only, blank and literal text, zero, absent and invalid fields")
    func storedSendInfoValuesRoundTrip() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic-send-metadata-project"
        let session = "synthetic-send-metadata-chat"
        let other = "synthetic-send-metadata-other-chat"
        try db.insertProject(id: root, name: "Synthetic metadata", path: root)
        try db.insertSession(id: session, projectId: root, title: "Synthetic metadata", directory: root)
        try db.insertSession(id: other, projectId: root, title: "Synthetic other", directory: root)
        let date = Date(timeIntervalSince1970: 1_704_067_200)
        let timestampOnly = MessageSendInfo(sentAt: date)
        let numbers = MessageSendInfo(temperature: 0, topP: 0.001, maxTokens: 0, sentAt: date)
        let invalidDate = MessageSendInfo(sentAt: Date(timeIntervalSince1970: 300_000_000_000))
        let blankIDs = MessageSendInfo(modelID: "", providerID: " \t\n", variant: "\u{00A0}", sentAt: date)
        let literalIDs = MessageSendInfo(modelID: "fixture/model-e\u{0301}:β ", providerID: " fixture/Рrovider:% ",
            variant: " \u{00E9} ", sentAt: date)
        let expected: [(String, MessageSendInfo?, String?)] = [
            ("timestamp-only", timestampOnly, nil),
            ("recorded-numbers", numbers, "Synthetic recorded summary"),
            ("invalid-date", invalidDate, nil),
            ("no-metadata", nil, nil),
            ("blank-ids", blankIDs, nil),
            ("literal-ids", literalIDs, nil),
        ]
        for (id, info, summary) in expected {
            let metadata = MessageMetadataCodec.encode(sendInfo: info, contextSummary: summary)
            try db.insertMessage(id: id, sessionId: session, role: "user",
                                 content: "Synthetic saved row", metadata: metadata)
        }
        let foreign = try #require(MessageMetadataCodec.encode(sendInfo: sendInfo(), contextSummary: nil))
        try db.insertMessage(id: "other-chat-row", sessionId: other, role: "user",
                             content: "Synthetic other row", metadata: foreign)

        let rows = try db.getMessagesBySession(sessionId: session)
        let tail = try db.getMessageTail(sessionId: session, take: expected.count)
        #expect(rows.map(\.id) == expected.map { $0.0 })
        #expect(tail.map(\.id) == rows.map(\.id))
        try #require(rows.count == expected.count && tail.count == expected.count)
        for (index, entry) in expected.enumerated() {
            #expect(rows[index].sessionId.utf8.elementsEqual(session.utf8))
            #expect(rows[index].metadata == tail[index].metadata)
            if entry.1 != nil { try #require(rows[index].metadata != nil) }
            else { #expect(rows[index].metadata == nil) }
            let decoded = MessageMetadataCodec.decode(rows[index].metadata)
            #expect(decoded.sendInfo == entry.1)
            #expect(decoded.contextSummary == entry.2)
            #expect(!decoded.wasInterrupted)
        }
        let absent = try #require(MessageMetadataCodec.decode(rows[0].metadata).sendInfo)
        #expect(absent.sentAt == date && absent.temperature == nil && absent.topP == nil && absent.maxTokens == nil)
        #expect(absent.providerID == nil && absent.modelID == nil && absent.variant == nil)
        let recorded = try #require(MessageMetadataCodec.decode(rows[1].metadata).sendInfo)
        #expect(recorded.temperature == 0 && recorded.topP == 0.001 && recorded.maxTokens == 0)
        #expect(MessageMetadataCodec.decode(rows[2].metadata).sendInfo?.sentAt == invalidDate.sentAt)
        #expect(MessageMetadataCodec.decode(rows[3].metadata).sendInfo == nil)
        for (index, original) in [(4, blankIDs), (5, literalIDs)] {
            let decoded = try #require(MessageMetadataCodec.decode(rows[index].metadata).sendInfo)
            let provider = try #require(decoded.providerID)
            let model = try #require(decoded.modelID)
            let variant = try #require(decoded.variant)
            let originalProvider = try #require(original.providerID)
            let originalModel = try #require(original.modelID)
            let originalVariant = try #require(original.variant)
            #expect(provider.utf8.elementsEqual(originalProvider.utf8))
            #expect(model.utf8.elementsEqual(originalModel.utf8))
            #expect(variant.utf8.elementsEqual(originalVariant.utf8))
        }
        #expect(try db.getMessagesBySession(sessionId: other).map(\.id) == ["other-chat-row"])
    }

    @Test("Пустая причина не пишется в метаданные")
    func emptySummaryIsNil() {
        let json = MessageMetadataCodec.encode(sendInfo: sendInfo(), contextSummary: "   ")
        let decoded = MessageMetadataCodec.decode(json)
        #expect(decoded.contextSummary == nil)
        #expect(decoded.sendInfo == sendInfo())
    }

    @Test("Старая строка с чистым MessageSendInfo читается как раньше")
    func legacySendInfoJSONStillDecodes() throws {
        let info = sendInfo()
        let legacyJSON = try #require(MessageMetadataCodec.encodeLegacySendInfoOnly(info))
        let decoded = MessageMetadataCodec.decode(legacyJSON)
        #expect(decoded.sendInfo == info)
        #expect(decoded.contextSummary == nil)
        #expect(!decoded.wasInterrupted)
    }

    @Test("Остановка сохраняется даже без прочих метаданных")
    func interruptedIsAnIndependentMetadataValue() throws {
        let stored = try #require(MessageMetadataCodec.encode(sendInfo: nil, contextSummary: nil, wasInterrupted: true))
        #expect(MessageMetadataCodec.decode(stored) == MessageMetadataCodec.Decoded(wasInterrupted: true))
        #expect(MessageMetadataCodec.encode(sendInfo: nil, contextSummary: nil) == nil)
        #expect(!MessageMetadataCodec.decode(#"{"contextSummary":"Earlier envelope"}"#).wasInterrupted)
    }

    @Test("Recovered metadata retains legacy send info, context and the original representation")
    func recoveryMarkerKeepsTypedAndRawMetadata() throws {
        let legacy = try #require(MessageMetadataCodec.encodeLegacySendInfoOnly(sendInfo()))
        let modern = try #require(MessageMetadataCodec.encode(sendInfo: sendInfo(), contextSummary: "Контекст"))
        for input in [legacy, modern, #" { "unknown": [true, "café"] } "#, "broken JSON 💬"] {
            let repacked = try MessageMetadataCodec.encodeInterruptedRecovery(input)
            let decoded = AppLog.$failureSink.withValue({ _ in }) {
                MessageMetadataCodec.decode(repacked)
            }
            let prior = AppLog.$failureSink.withValue({ _ in }) {
                MessageMetadataCodec.decode(input)
            }
            #expect(decoded.wasInterrupted)
            #expect(decoded.sendInfo == prior.sendInfo)
            #expect(decoded.contextSummary == prior.contextSummary)
            let stored = try JSONDecoder().decode(RecoveryMetadataProbe.self, from: Data(repacked.utf8))
            #expect(stored.metadataBeforeInterruption.utf8.elementsEqual(input.utf8))
            #expect(try MessageMetadataCodec.encodeInterruptedRecovery(repacked) == repacked)
        }
        let ordinaryStop = try #require(MessageMetadataCodec.encode(
            sendInfo: sendInfo(), contextSummary: nil, wasInterrupted: true))
        #expect(try MessageMetadataCodec.encodeInterruptedRecovery(ordinaryStop) == ordinaryStop)
    }

    private struct RecoveryMetadataProbe: Decodable {
        let metadataBeforeInterruption: String
    }

    @Test("Пустые метаданные дают nil без падения")
    func nilMetadataDecodesCleanly() {
        let decoded = MessageMetadataCodec.decode(nil)
        #expect(decoded.sendInfo == nil)
        #expect(decoded.contextSummary == nil)
    }
}
