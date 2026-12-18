import Foundation

import MyCoderCore
import MyCoderStorage
package enum MessageIDGenerator {
    /// - Input: нет.
    /// - Output: id сообщения вида `msg_<12 hex-цифр миллисекунд>`.
    /// - What: кодирует текущее время в миллисекундах, чтобы id шли по порядку.
    /// - Dependencies: `Date`, `String(format:)`.
    package static func next() -> String {
        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        let suffix = String(format: "%012x", millis)
        return "msg_\(suffix)"
    }
}
