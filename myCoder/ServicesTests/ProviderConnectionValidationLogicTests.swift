import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("PROV-08 provider connection validation")
struct ProviderConnectionValidationLogicTests {
    @Test("valid OpenAI-compatible model response is connected")
    func validModelResponse() {
        let body = Data(#"{"data":[{"id":"gpt-test"}]}"#.utf8)
        #expect(ProviderConnectionValidationLogic.isValidModelsResponse(statusCode: 200, body: body))
    }

    @Test("HTTP success with invalid body is not connected")
    func invalidBodyFails() {
        #expect(!ProviderConnectionValidationLogic.isValidModelsResponse(statusCode: 200, body: Data("<html>login</html>".utf8)))
    }

    @Test("blank alternate ID falls back to a valid model name")
    func blankAlternateIDUsesName() {
        let body = Data(#"{"models":[{"id":"  ","name":"qwen-coder"}]}"#.utf8)
        #expect(ProviderConnectionValidationLogic.isValidModelsResponse(statusCode: 200, body: body))
    }

    @Test("model extraction filters blanks, falls back to names, and deduplicates")
    func modelExtractionIsCanonical() {
        let body = Data(#"{"data":[{"id":"  "},{"id":"gpt-test"},{"id":"gpt-test"}],"models":[{"id":" ","name":"models/qwen-coder"}]}"#.utf8)
        #expect(ProviderConnectionValidationLogic.modelIDs(from: body) == ["gpt-test", "qwen-coder"])
    }

    @Test("Combined model dialects retain exact direct IDs and caps under the displayed IDs")
    func combinedModelIDsAndOutputCapsAgree() {
        let body = Data("""
        {
          "data": [
            {"id":" models/direct ","max_output_tokens":2048},
            {"id":"models/exact","max_output_tokens":256},
            {"id":"collision","max_output_tokens":3072},
            {"id":"collision","max_output_tokens":0},
            {"id":"  ","name":"not-an-advertised-id","max_output_tokens":37}
          ],
          "models": [
            {"id":"  ","name":" models/alpha ","max_output_tokens":"512"},
            {"name":"models/collision","max_output_tokens":128},
            {"name":"models/alt-only","top_provider":{"max_completion_tokens":1024}},
            {"name":"models/","max_output_tokens":99}
          ]
        }
        """.utf8)
        #expect(ProviderConnectionValidationLogic.modelIDs(from: body)
                == ["alpha", "alt-only", "collision", "models/direct", "models/exact"])
        #expect(ModelOutputLimitLogic.outputLimits(fromModelsResponse: body)
                == ["alpha": 512, "alt-only": 1024, "collision": 3072, "models/direct": 2048, "models/exact": 256])
    }

    @Test("An empty primary array does not hide the alternate output cap")
    func emptyPrimaryArrayStillProvidesCap() {
        let body = Data(#"{"data":[],"models":[{"id":"models/chat","max_output_tokens":1024}]}"#.utf8)
        #expect(ProviderConnectionValidationLogic.modelIDs(from: body) == ["chat"])
        #expect(ModelOutputLimitLogic.outputLimits(fromModelsResponse: body) == ["chat": 1024])
    }

    @Test("Legacy names can provide metadata but cannot override an advertised ID")
    func legacyCatalogMetadataDoesNotOverrideRealModelID() {
        let body = Data("""
        {"data":[
          {"id":"actual","max_output_tokens":4096},
          {"name":"models/actual","max_output_tokens":7},
          {"name":"models/manual","max_output_tokens":16}
        ]}
        """.utf8)
        #expect(ProviderConnectionValidationLogic.modelIDs(from: body) == ["actual"])
        #expect(ModelOutputLimitLogic.outputLimits(fromModelsResponse: body) == ["actual": 4096, "manual": 16])
    }

    @Test("empty model list is not connected")
    func emptyModelsFail() {
        let body = Data(#"{"data":[]}"#.utf8)
        #expect(!ProviderConnectionValidationLogic.isValidModelsResponse(statusCode: 200, body: body))
    }

    @Test("non-success HTTP status is not connected even with model JSON")
    func nonSuccessFails() {
        let body = Data(#"{"data":[{"id":"gpt-test"}]}"#.utf8)
        #expect(!ProviderConnectionValidationLogic.isValidModelsResponse(statusCode: 401, body: body))
    }

    @Test("Model refresh diagnostics report the actual status or its absence")
    func modelRefreshFailureMetadata() {
        for status in [401, 429, 503] {
            #expect(ProviderConnectionValidationLogic.modelRefreshFailureMessage(statusCode: status)
                    == "Model request failed (HTTP \(status)).")
        }
        #expect(ProviderConnectionValidationLogic.modelRefreshFailureMessage(statusCode: nil)
                == "Model request failed (no HTTP status).")
    }
}
