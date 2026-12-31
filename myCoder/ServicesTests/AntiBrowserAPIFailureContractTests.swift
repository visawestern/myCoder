import Foundation
import Testing
@testable import MyCoderServices

@Suite("AntiBrowser missing-tab machine-code and HTTP contract")
struct AntiBrowserAPIFailureContractTests {
    struct Sample: Sendable {
        let status: Int
        let body: String
        let code: String?
        let missing: Bool
        let unauthorized: Bool

        init(_ status: Int, _ body: String, code: String?,
             missing: Bool = false, unauthorized: Bool = false) {
            self.status = status
            self.body = body
            self.code = code
            self.missing = missing
            self.unauthorized = unauthorized
        }
    }

    @Test("Only a supported status with the exact missing-tab code authorizes recovery",
          arguments: [
            Sample(400, #"{"error":"no_tab"}"#, code: "no_tab", missing: true),
            Sample(404, #"{"error":"no_tab"}"#, code: "no_tab", missing: true),
            Sample(400, #"{"error":{"code":"no_tab","message":"Вкладка не найдена","field":"tab_key"}}"#,
                   code: "no_tab", missing: true),
            Sample(404, #"{"error":{"code":"no_tab","message":"Old tab unavailable"}}"#,
                   code: "no_tab", missing: true),
            Sample(200, #"{"error":"no_tab"}"#, code: "no_tab"),
            Sample(401, #"{"error":"no_tab"}"#, code: "no_tab", unauthorized: true),
            Sample(403, #"{"error":"no_tab"}"#, code: "no_tab", unauthorized: true),
            Sample(500, #"{"error":"no_tab"}"#, code: "no_tab"),
            Sample(400, #"{"error":{"code":"bad_request","message":"Diagnostic mentions no_tab"}}"#,
                   code: "bad_request"),
            Sample(404, #"{"error":{"code":"not_found","message":"no_tab is not this error"}}"#,
                   code: "not_found"),
            Sample(400, #"{"error":"not_no_tab"}"#, code: "not_no_tab"),
            Sample(400, #"{"error":{"code":"no_tab_extra","message":"Unknown code"}}"#,
                   code: "no_tab_extra"),
            Sample(400, #"{"error":"NO_TAB"}"#, code: "NO_TAB"),
            Sample(400, #"{"error":" no_tab"}"#, code: " no_tab"),
            Sample(400, #"{"error":{"message":"no_tab"}}"#, code: nil),
            Sample(400, #"{"error":{"code":1,"message":"no_tab"}}"#, code: nil),
            Sample(400, #"{"message":"no_tab"}"#, code: nil),
            Sample(400, "no_tab", code: nil)
          ])
    func exactRecoveryClassification(_ sample: Sample) {
        let failure = AntiBrowserAPIFailure(status: sample.status, body: Data(sample.body.utf8))
        #expect(failure.status == sample.status)
        #expect(failure.engineCode == sample.code)
        #expect(failure.isMissingTab == sample.missing)
        #expect(failure.isUnauthorized == sample.unauthorized)
    }

    @Test("Strict recovery leaves server error display and missing metadata intact")
    func keepsDiagnostics() {
        let failure = AntiBrowserAPIFailure(status: 400,
            body: Data(#"{"error":{"code":"bad_request","message":"The diagnostic no_tab is not a code"}}"#.utf8))
        #expect(failure.message == "The diagnostic no_tab is not a code")
        #expect(failure.description == "API 400: The diagnostic no_tab is not a code")
        #expect(!failure.isMissingTab)

        let empty = AntiBrowserAPIFailure(status: 500, body: Data(#"{"error":{}}"#.utf8))
        #expect(empty.engineCode == nil)
        #expect(empty.message == #"{"error":{}}"#)
        #expect(!empty.isMissingTab)

        let malformed = AntiBrowserAPIFailure(status: 500, body: Data([0xFF, 0xFE]))
        #expect(malformed.description == "API 500: ")
        #expect(!malformed.isUnauthorized)
    }
}
