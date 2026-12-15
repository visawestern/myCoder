import Foundation

import MyCoderCore
import MyCoderStorage
/// Route type for smart fallback sending messages
package enum SmartSendRoute: Equatable {
    /// Direct API call with endpoint
    case directAPI(ChatAPIEndpoint)
    /// Smart element detection with selector
    case smartElement(String, ElementType)
    /// Standard browser automation from catalog
    case browserAutomation
    /// No route available
    case none
}

/// Result of a send attempt
package struct SendAttempt: Codable, Equatable {
    /// Method used
    package let method: String
    /// Whether attempt succeeded
    package let success: Bool
    /// Duration in seconds
    package let duration: TimeInterval
    /// Error message (if any)
    package let error: String?
    /// Response (if any)
    package let response: String?
    /// Confidence score
    package let confidence: Float

    package init(method: String, success: Bool, duration: TimeInterval, error: String? = nil, response: String? = nil, confidence: Float) {
        self.method = method
        self.success = success
        self.duration = duration
        self.error = error
        self.response = response
        self.confidence = confidence
    }

}

/// Complete send result with all attempts
package struct SendResult: Codable, Equatable {
    /// Whether overall send succeeded
    package let success: Bool
    /// Final response (if any)
    package let response: String?
    /// All attempts made
    package let attempts: [SendAttempt]
    /// Method that ultimately succeeded
    package let winningMethod: String?
    /// Total duration
    package let duration: TimeInterval

    package init(success: Bool, response: String? = nil, attempts: [SendAttempt], winningMethod: String? = nil, duration: TimeInterval) {
        self.success = success
        self.response = response
        self.attempts = attempts
        self.winningMethod = winningMethod
        self.duration = duration
    }

}

/// Endpoint update from failure analysis
package struct EndpointUpdate: Codable, Equatable {
    /// Updated endpoint
    package let endpoint: ChatAPIEndpoint
    /// Reason for update
    package let reason: String
    /// Confidence in update
    package let confidence: Float

    package init(endpoint: ChatAPIEndpoint, reason: String, confidence: Float) {
        self.endpoint = endpoint
        self.reason = reason
        self.confidence = confidence
    }

}
