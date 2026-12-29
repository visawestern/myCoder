import Foundation
import Testing
@testable import MyCoderCore

@Suite("Ordinary compaction requires a positive current-attempt input rejection")
struct OrdinaryContextOverflowClassifierTests {
    private typealias Classifier = OrdinaryContextOverflowClassifier
    private let chat = Data("chat-A".utf8)
    private let turn = UUID()
    private let request = UUID()
    private let attempt = UUID()
    private let route = UUID()
    private let provider = Data("provider-A".utf8)
    private let model = Data("model-A".utf8)
    private let exact = #"{"error":{"code":"context_length_exceeded","type":"invalid_request_error","param":"messages"}}"#

    private func owner(chat: Data? = nil, turn: UUID? = nil, request: UUID? = nil,
                       attempt: UUID? = nil, route: UUID? = nil, provider: Data? = nil,
                       model: Data? = nil) -> Classifier.Owner {
        .init(chatID: chat ?? self.chat, turnID: turn ?? self.turn, requestID: request ?? self.request,
              attemptID: attempt ?? self.attempt, routeEpochID: route ?? self.route,
              providerID: provider ?? self.provider, modelID: model ?? self.model)
    }

    private func observation(_ body: String? = nil, owner observed: Classifier.Owner? = nil,
                             api: Classifier.API = .openAICompatibleChatCompletions,
                             status: Int = 400, capture: Classifier.Body? = nil,
                             payload: Classifier.PayloadState = .noAcceptedModelPayload)
        -> Classifier.Observation {
        .httpResponse(.init(owner: observed ?? owner(), api: api, status: status,
                            body: capture ?? .complete(Data((body ?? exact).utf8)),
                            payloadState: payload))
    }

    @Test("One explicit error envelope produces only the exact owner-scoped fact",
          arguments: [
              #"{"error":{"code":"context_length_exceeded"}}"#,
              #"{"error":{"code":"context_length_exceeded","type":"invalid_request_error","param":"messages"}}"#,
              #"{"error":{"code":"context_length_exceeded","type":null,"param":null}}"#,
              #"{"error":{"code":"context_length_exceeded","param":"messages","message":":: quoted \"context\" : }} ["}}"#,
              #"{"\u0065rror":{"c\u006fde":"context_length_exceede\u0064"},"metadata":{"extra":[1,{},["a:b","\\","\""]]}}"#
          ])
    func positiveStructuredEvidence(_ body: String) throws {
        let actualOwner = owner()
        let receipt = try #require(Classifier.classify(observation(body), currentOwner: actualOwner))
        #expect(receipt.owner == actualOwner)
        #expect(receipt.code == .contextLengthExceeded)
        #expect(receipt.httpStatus == 400)
    }

    @Test("Only the supported HTTP input-error status and no other response category",
          arguments: [200, 201, 399, 401, 402, 403, 404, 408, 409, 413, 422, 429, 500, 502, 503, 504])
    func otherHTTPStatusesAreNotEvidence(_ status: Int) {
        #expect(Classifier.classify(observation(status: status), currentOwner: owner()) == nil)
    }

    @Test("Actual complete supported rejection required; EOF, accepted response and cancellation are not overflow")
    func physicalResponseAdmission() {
        for failure in [Classifier.Observation.transportFailure, .endOfStream, .providerFinish, .cancellation,
                        observation(api: .unsupported), observation(capture: .incomplete),
                        observation(payload: .acceptedOrUnknown)] {
            #expect(Classifier.classify(failure, currentOwner: owner()) == nil)
        }
    }

    @Test("Same message text and even the same error code do not migrate to a different attempt or route")
    func currentOwnerBinding() {
        let foreignOwners = [
            owner(chat: Data("chat-B".utf8)), owner(turn: UUID()), owner(request: UUID()),
            owner(attempt: UUID()), owner(route: UUID()), owner(provider: Data("provider-B".utf8)),
            owner(model: Data("model-B".utf8)), owner(chat: Data()), owner(provider: Data()), owner(model: Data())
        ]
        for foreign in foreignOwners {
            #expect(Classifier.classify(observation(owner: foreign), currentOwner: owner()) == nil)
        }
        let missingIdentity = owner(provider: Data())
        #expect(Classifier.classify(observation(owner: missingIdentity), currentOwner: missingIdentity) == nil)
        let nfc = "\u{00E9}", nfd = "e\u{0301}"
        #expect(nfc == nfd)
        #expect(Data(nfc.utf8) != Data(nfd.utf8))
        let exactNFC = owner(provider: Data(nfc.utf8), model: Data(nfc.utf8))
        #expect(Classifier.classify(observation(owner: exactNFC), currentOwner: exactNFC) != nil)
        #expect(Classifier.classify(observation(owner: owner(provider: Data(nfd.utf8), model: Data(nfc.utf8))),
                                   currentOwner: exactNFC) == nil)
        #expect(Classifier.classify(observation(owner: owner(provider: Data(nfc.utf8), model: Data(nfd.utf8))),
                                   currentOwner: exactNFC) == nil)
    }

    @Test("Generic prose, different codes, output limits and contradictory envelopes never trigger compaction",
          arguments: [
              "context_length_exceeded",
              #"{"message":"maximum context length; context_length_exceeded"}"#,
              #"{"code":"context_length_exceeded"}"#,
              #"{"error":"context_length_exceeded"}"#,
              #"{"error":{"message":"context_length_exceeded"}}"#,
              #"{"error":{"type":"context_length_exceeded"}}"#,
              #"{"error":{"code":"CONTEXT_LENGTH_EXCEEDED"}}"#,
              #"{"error":{"code":"context_length_exceeded "}}"#,
              #"{"error":{"code":"context_window_exceeded"}}"#,
              #"{"error":{"code":"max_tokens"}}"#,
              #"{"error":{"code":"max_completion_tokens"}}"#,
              #"{"error":{"code":"invalid_request_error","message":"context_length_exceeded"}}"#,
              #"{"error":{"code":null}}"#,
              #"{"error":{"code":400}}"#,
              #"{"error":{"code":true}}"#,
              #"{"error":{"code":["context_length_exceeded"]}}"#,
              #"{"error":{"code":{"value":"context_length_exceeded"}}}"#,
              #"{"error":{"code":"context_length_exceeded","type":"rate_limit_error"}}"#,
              #"{"error":{"code":"context_length_exceeded","type":"server_error"}}"#,
              #"{"error":{"code":"context_length_exceeded","param":"input"}}"#,
              #"{"error":{"code":"context_length_exceeded","param":"max_tokens"}}"#,
              #"{"error":{"code":"context_length_exceeded","param":"max_completion_tokens"}}"#,
              #"{"error":{"code":"context_length_exceeded","param":false}}"#,
              #"{"error":{"code":"context_length_exceeded","type":[]}}"#,
              #"{"error":{"code":"context_length_exceeded"},"choices":[]}"#,
              #"{"error":{"code":"context_length_exceeded"},"output":null}"#,
              #"{"data":{"error":{"code":"context_length_exceeded"}}}"#,
              #"{"error":{"message":{"code":"context_length_exceeded"}}}"#,
              #"{"choices":[{"message":{"content":"{\"error\":{\"code\":\"context_length_exceeded\"}}"}}]}"#,
              #"data: {"error":{"code":"context_length_exceeded"}}"#
          ])
    func falsePositiveEnvelope(_ body: String) {
        #expect(Classifier.classify(observation(body), currentOwner: owner()) == nil)
    }

    @Test("Malformed/ambiguous JSON, duplicate names and truncated fragments are unknown",
          arguments: [
              "",
              #"{"error":{"code":"context_length_exceeded"}"#,
              #"{"error":{"code":"context_length_exceeded",}}"#,
              #"{"error":{"code":"context_length_exceeded"},"meta":[1,]}"#,
              #"{"error":{"code":"context_length_exceeded"}}{}"#,
              #"{"error":{"code":"context_length_exceeded"}}suffix"#,
              #"[{"error":{"code":"context_length_exceeded"}}]"#,
              #"{"error":{"code":"invalid_request_error","code":"context_length_exceeded"}}"#,
              #"{"error":{"code":"context_length_exceeded","code":"invalid_request_error"}}"#,
              #"{"error":{"code":"context_length_exceeded","c\u006fde":"context_length_exceeded"}}"#,
              #"{"error":{"code":"context_length_exceeded"},"\u0065rror":{}}"#,
              #"{"error":{"code":"context_length_exceeded"},"meta":[{"a":1,"a":1}]}"#,
              #"{"error":{"code":"context_length_exceeded"},"meta":{"\u00E9":1,"e\u0301":2}}"#
          ])
    func malformedOrDuplicate(_ body: String) {
        #expect(Classifier.classify(observation(body), currentOwner: owner()) == nil)
    }

    @Test("Raw body and nesting bounds fail closed rather than partially inspect a marker")
    func boundedInspection() {
        let text = String(exact.dropLast()) + #","extra":""# + String(repeating: "x", count: 64 * 1024) + #""}"#
        #expect(Classifier.classify(observation(text), currentOwner: owner()) == nil)
        let deep = String(exact.dropLast()) + #","extra":"# + String(repeating: "[", count: 64)
            + "0" + String(repeating: "]", count: 64) + "}"
        #expect(Classifier.classify(observation(deep), currentOwner: owner()) == nil)
        var invalidUTF8 = Data(exact.dropLast().utf8)
        invalidUTF8.append(contentsOf: Data(#","extra":""#.utf8))
        invalidUTF8.append(contentsOf: [0xFF])
        invalidUTF8.append(contentsOf: Data(#""}"#.utf8))
        #expect(Classifier.classify(observation(capture: .complete(invalidUTF8)), currentOwner: owner()) == nil)
    }
}
