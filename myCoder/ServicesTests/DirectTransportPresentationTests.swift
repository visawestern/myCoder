import Foundation
import Testing

@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Direct final-error presentation keeps endpoint details private")
struct DirectTransportPresentationTests {
    private static let prefix = "Could not reach the provider: "
    private static let suffix = ". Check the address/port and that the server is running."

    enum EndpointFailure: CaseIterable, Sendable {
        case noResponse, invalidAddress

        var cause: String {
            switch self {
            case .noResponse: "No response from "
            case .invalidAddress: "Invalid provider URL: "
            }
        }

        var safeCause: String {
            switch self {
            case .noResponse: "No response from the configured address"
            case .invalidAddress: "Invalid provider URL"
            }
        }
    }

    @Test("The final chat error omits configured address, user info, path and query",
          arguments: EndpointFailure.allCases)
    func endpointDoesNotAppear(failure: EndpointFailure) {
        let account = "fixture-account"
        let marker = "fixture-value-\(UUID().uuidString)"
        let path = "fixture-path"
        let query = "fixture-query"
        let endpoint = "https://\(account):\(marker)@fixture.invalid/\(path)/chat/completions?fixture=\(query)"
        let originalAddress = switch failure {
        case .noResponse: endpoint
        case .invalidAddress: "https://[" + endpoint
        }
        let underlying = failure.cause + originalAddress
        let error: Error = DirectChatError.transport(underlying)
        // The same Foundation accessor is used by final chat text and status.
        let displayed = error.localizedDescription
        let metadataOnly = displayed == Self.prefix + failure.safeCause + Self.suffix
        let includesAddressPart = [account, marker, path, query].contains { displayed.contains($0) }
        #expect(metadataOnly)
        #expect(!includesAddressPart)
        // The typed error carries the original transport value for forwarding.
        if case .transport(let raw) = error as? DirectChatError {
            let originalUnchanged = raw == underlying
            #expect(originalUnchanged)
        } else {
            Issue.record("Expected the original transport error case")
        }
    }

    @Test("A registered value crossing the preview edge is masked before cropping")
    func longDetailsAreRedactedBeforeTrimming() {
        let marker = "fixture-value-\(UUID().uuidString)"
        SecretRedactor.register(marker)
        let padding = String(repeating: "λ", count: 180)
        let error: Error = DirectChatError.transport(padding + marker + String(repeating: "я", count: 30))
        let displayed = error.localizedDescription
        let exposesMarker = displayed.contains(marker.prefix(17))
        #expect(!exposesMarker)
        #expect(displayed.contains("…[masked]"))
        #expect(displayed.hasSuffix(Self.suffix))
    }

    @Test("Escaped nested values are masked in generic transport details")
    func nestedTransportDetailIsMasked() throws {
        let stem = "fixture-\(UUID().uuidString)"
        let marker = stem + "/\\\"\n"
        SecretRedactor.register(marker)
        let nested = try JSONEncoder().encode(["sample": marker])
        let outer = try JSONEncoder().encode(["detail": String(decoding: nested, as: UTF8.self)])
        let error: Error = DirectChatError.transport(String(decoding: outer, as: UTF8.self))
        let displayed = error.localizedDescription
        let exposesOriginalOrEscaped = displayed.contains(stem)
        #expect(!exposesOriginalOrEscaped)
        #expect(displayed.contains("…[masked]"))
    }

    @Test("Plain status wording and other error categories retain their display")
    func ordinaryCasesAreUnchanged() {
        let messages: [(DirectChatError, String)] = [
            (.transport("Ordinary Unicode notice: готово"), Self.prefix + "Ordinary Unicode notice: готово" + Self.suffix),
            (.transport("model rotation: empty model list"), Self.prefix + "model rotation: empty model list" + Self.suffix),
            (.http(status: 503, body: "temporary busy"), "Provider returned HTTP 503 — temporary busy"),
            (.provider("provider busy"), "The provider returned an error: provider busy"),
            (.decode, "The provider's response could not be parsed (unexpected format)."),
            (.emptyResponse, "The provider returned an empty response. Check the selected model and retry."),
            (.quotaBlocked("wait for next window"), "wait for next window")
        ]
        for (error, expected) in messages {
            #expect((error as Error).localizedDescription == expected)
        }
    }

    @Test("Oversized diagnostics are omitted before any partial preview")
    func oversizedTransportDetailIsOmitted() {
        let error: Error = DirectChatError.transport(String(repeating: "я", count: 256 * 1024 + 1))
        let omitted = error.localizedDescription == "…[masked]"
        #expect(omitted)
    }
}
