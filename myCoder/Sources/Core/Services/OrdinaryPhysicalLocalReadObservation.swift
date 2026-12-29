import Foundation
import CryptoKit

/// Host-only observation from an actual successful local filesystem read
/// branch. This is separate from a provider/wire "observed" result. It is
/// not a resource freshness token: local external writes can happen anytime.
package struct OrdinaryPhysicalLocalReadObservation: Equatable, Sendable {
    package let tool: WebEmulatedTool
    package let normalizedArguments: [String: String]
    package let returnedTextSHA256: Data

    /// Call only immediately after actual successful filesystem I/O, not
    /// from result text, cached output, a denial, or a reconstructed card.
    package init?(successfulPhysicalTool tool: WebEmulatedTool,
                  normalizedArguments: [String: String], returnedText: String) {
        guard tool == .listDir || tool == .readFile else { return nil }
        self.tool = tool
        self.normalizedArguments = normalizedArguments
        returnedTextSHA256 = Data(SHA256.hash(data: Data(returnedText.utf8)))
    }
}
