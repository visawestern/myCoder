import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("1.8 · Rotation cooldown reason agrees with the response")
struct RotationCooldownReasonContractTests {
    struct Sample: Sendable {
        let status: Int
        let body: String
        let reason: ModelCooldownReason
        let claimedSeconds: TimeInterval?

        init(_ status: Int, _ body: String, _ reason: ModelCooldownReason,
             claimedSeconds: TimeInterval? = nil) {
            self.status = status
            self.body = body
            self.reason = reason
            self.claimedSeconds = claimedSeconds
        }
    }

    @Test("Quota and key failures remain distinct on the actual rotation cooldown",
          arguments: [
            Sample(403, "Insufficient credits [retry-after: 86400]", .rateLimited, claimedSeconds: 86400),
            Sample(403, "Insufficient funds", .rateLimited),
            Sample(403, "API key lacks permission", .credentialsRejected),
            Sample(403, "Insufficient permissions", .credentialsRejected),
            Sample(403, #"{"error":{"code":"insufficient_scope"}}"#, .credentialsRejected),
            Sample(401, "invalid API key", .credentialsRejected),
            Sample(404, "model not found", .notFound),
            Sample(429, "", .rateLimited)
          ])
    func recordedReasonMatchesSwitch(sample: Sample) async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let primary = RotationTarget(providerID: "primary", baseURL: "fixture://primary", apiKey: nil, model: "same-id")
        let backup = RotationTarget(providerID: "backup", baseURL: "fixture://backup", apiKey: nil, model: "same-id")
        let store = ModelCooldownStore()
        let runner = ModelRotationRunner(targets: [primary, backup], store: store, now: { now },
                                         sleep: { _ in throw CancellationError() }, jitter: { 0 })
        var requested: [RotationTarget] = []
        var events: [RotationEvent] = []
        let result = try await runner.run(onEvent: { events.append($0) }) { target in
            requested.append(target)
            if target == primary {
                throw DirectChatError.http(status: sample.status, body: sample.body)
            }
            return "fixture answer"
        }

        #expect(requested == [primary, backup])
        #expect(result.target == backup)
        #expect(store.cooldownReason(for: primary.key) == sample.reason)
        #expect(store.cooldownReason(for: backup.key) == nil)
        let checkTime = now.addingTimeInterval(300)
        let claimedReset = sample.claimedSeconds.map { now.addingTimeInterval($0) }
        #expect(store.availability(for: primary.key, now: now) == .resting(until: checkTime, claimedReset: claimedReset))
        #expect(store.availability(for: primary.key, now: checkTime) == .checkDue(since: checkTime))
        let reason: RotationSwitchReason = sample.reason == .rateLimited ? .limit : .broken
        #expect(events.contains(.switched(from: primary, to: backup, reason: reason)))
    }
}
