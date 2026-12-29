import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderServices

/// Assertions consume only the finite content-free physical diagnostic fields.
enum OrdinaryH06DiagnosticFixture {
    static func sink(_ lines: SendableBox<[String]>) -> StreamDiagnostics.Sink {
        .init(isEnabled: { true }, log: { line in
            if line.hasPrefix("[ATTEMPT] ") { lines.mutate { $0.append(line) } }
        })
    }

    static func assertReceipts(_ lines: [String], bodies: [Data], reasons: [String], causes: [String]) {
        let fields = lines.map { line in
            Dictionary(line.dropFirst("[ATTEMPT] ".count)
                .components(separatedBy: " · ").compactMap { entry -> (String, String)? in
                    let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
                    return parts.count == 2 ? (parts[0], parts[1]) : nil
                }, uniquingKeysWith: { first, _ in first })
        }
        #expect(fields.count == bodies.count)
        #expect(fields.compactMap { $0["dispatch_reason"] } == reasons)
        #expect(fields.compactMap { $0["retry_reason"] } == causes)
        #expect(fields.compactMap { $0["wire_body_bytes"] } == bodies.map { String($0.count) })
        let ids = fields.compactMap { $0["attempt_id"] }.compactMap { UUID(uuidString: $0) }
        #expect(ids.count == bodies.count && Set(ids).count == ids.count)
        let all = lines.joined(separator: "\n")
        for sentinel in [".mycoder.test", "old instruction", "old factual result", "current request",
                         "old task completed", "synthetic", "fixed harness", "unsupported_tools"] {
            #expect(!all.contains(sentinel))
        }
    }
}
