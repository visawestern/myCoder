import Foundation

enum StoredToolPartIdentity {
    /// - Input: the message owner, the provider's unchanged logical ID, and ordinal.
    /// - Output: the same physical ID for the same owner and tool slot.
    /// - What: Base64 segments are lossless and do not contain the delimiter.
    /// - Dependencies: Data.
    static func scoped(messageID: String, callID: String, slot: Int) -> String {
        let owner = Data(messageID.utf8).base64EncodedString()
        let call = Data(callID.utf8).base64EncodedString()
        return "tool-part:v1:\(owner):\(slot):\(call)"
    }
}
