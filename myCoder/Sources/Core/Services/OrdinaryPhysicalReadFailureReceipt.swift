import Foundation

/// A conservative fact from a failed local read, not a replay or retry policy.
/// Deterministic means the exact attempted input needs correction or a changed
/// resource, not that the filesystem can never change in the future.
package enum OrdinaryPhysicalReadFailureFact: String, Codable, Sendable {
    case pathMissing, notDirectory, targetIsDirectory, invalidPath, invalidEncoding, invalidFileFormat
    case requestedWindowOutsideFile
    case filesystemAccessDenied
    case temporarilyBusy, temporarilyInterrupted, temporarilyTimedOut, temporarilyResourceExhausted
    case failedUnknown

    package enum Category: String, Sendable {
        case deterministic, denied, transient, unknown
    }

    package var category: Category {
        switch self {
        case .pathMissing, .notDirectory, .targetIsDirectory, .invalidPath, .invalidEncoding,
             .invalidFileFormat, .requestedWindowOutsideFile:
            .deterministic
        case .filesystemAccessDenied: .denied
        case .temporarilyBusy, .temporarilyInterrupted, .temporarilyTimedOut, .temporarilyResourceExhausted:
            .transient
        case .failedUnknown: .unknown
        }
    }

    /// - Input: actual caught local filesystem error, not a tool message.
    /// - Output: a bounded stable fact, or nil for explicitly observed cancellation.
    /// - What: inspect only known native error codes and one underlying error;
    ///   never use arbitrary localized prose, paths or provider text.
    /// - Dependencies: Foundation NSError and POSIXErrorCode.
    package static func fromIOFailure(_ error: any Error) -> Self? {
        if error is CancellationError { return nil }
        let outer = error as NSError
        let underlying = outer.userInfo[NSUnderlyingErrorKey] as? NSError
        let errors = [outer, underlying].compactMap { $0 }
        guard !errors.contains(where: {
            ($0.domain == NSCocoaErrorDomain && $0.code == NSUserCancelledError)
                || ($0.domain == NSPOSIXErrorDomain && $0.code == Int(POSIXErrorCode.ECANCELED.rawValue))
        }) else { return nil }
        // A concrete POSIX cause is preferable to a generic Cocoa wrapper.
        for item in errors where item.domain == NSPOSIXErrorDomain {
            if let fact = fromPOSIX(item.code) { return fact }
        }
        for item in errors where item.domain == NSCocoaErrorDomain {
            if let fact = fromCocoa(item.code) { return fact }
        }
        return .failedUnknown
    }

    /// - Input: actual POSIX errno captured by Foundation.
    /// - Output: known conservative read-failure fact, or nil for an unknown errno.
    /// - What: classify only explicit, supported error codes.
    /// - Dependencies: POSIXErrorCode.
    private static func fromPOSIX(_ code: Int) -> Self? {
        guard let value = Int32(exactly: code), let error = POSIXErrorCode(rawValue: value) else { return nil }
        switch error {
        case .ENOENT: return .pathMissing
        case .ENOTDIR: return .notDirectory
        case .EISDIR: return .targetIsDirectory
        case .EINVAL, .ENAMETOOLONG: return .invalidPath
        case .EILSEQ: return .invalidEncoding
        case .EACCES, .EPERM: return .filesystemAccessDenied
        case .EAGAIN, .EBUSY: return .temporarilyBusy
        case .EINTR: return .temporarilyInterrupted
        case .ETIMEDOUT: return .temporarilyTimedOut
        case .EMFILE, .ENFILE: return .temporarilyResourceExhausted
        default: return nil
        }
    }

    /// - Input: actual Foundation file error code.
    /// - Output: known read-failure fact or nil for unsupported codes.
    /// - What: distinguish missing, permission, invalid path and decoding failures.
    /// - Dependencies: NSCocoaErrorDomain constants (domain checked by caller).
    private static func fromCocoa(_ code: Int) -> Self? {
        switch code {
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .pathMissing
        case NSFileReadNoPermissionError: return .filesystemAccessDenied
        case NSFileReadInvalidFileNameError, NSFileReadUnsupportedSchemeError: return .invalidPath
        case NSFileReadInapplicableStringEncodingError: return .invalidEncoding
        case NSFileReadCorruptFileError: return .invalidFileFormat
        default: return nil
        }
    }
}

/// Ephemeral typed host evidence from one actual local read failure branch.
/// The caller must already have passed the normal live access/owner gate.
/// This is not a successful read or proof of filesystem freshness.
package struct OrdinaryPhysicalLocalReadFailureObservation: Equatable, Sendable {
    package let tool: WebEmulatedTool
    package let normalizedArguments: [String: String]
    package let fact: OrdinaryPhysicalReadFailureFact
    package let returnedTextSHA256: Data

    private typealias Policy = OrdinaryRepeatReadPolicy<UUID, UUID>

    /// - Input: actual failed list_dir/read_file call and its caught local I/O error.
    /// - Output: a typed past failure observation, or nil on cancellation/unsupported arguments.
    /// - What: do not infer a failure from returned text or a cached/refused call.
    /// - Dependencies: fromIOFailure, exact normalized read key.
    package static func failedIO(tool: WebEmulatedTool, normalizedArguments: [String: String],
                                 error: any Error, returnedText: String) -> Self? {
        guard readKey(tool, normalizedArguments) != nil,
              let fact = OrdinaryPhysicalReadFailureFact.fromIOFailure(error) else { return nil }
        return .init(tool: tool, normalizedArguments: normalizedArguments, fact: fact,
                     returnedTextSHA256: Policy.wireDigest(returnedText))
    }

    /// - Input: actual decoded text line count and requested line offset from a failed read window.
    /// - Output: deterministic requested-window failure, only for a proven offset beyond the file.
    /// - What: a successful syscall is not a successful requested read window.
    /// - Dependencies: conservative typed read_file offset identity.
    package static func failedWindow(normalizedArguments: [String: String], offset: Int,
                                     actualLineCount: Int, returnedText: String) -> Self? {
        guard actualLineCount > 0, offset > actualLineCount,
              let key = readKey(.readFile, normalizedArguments), key.offset == offset else { return nil }
        return .init(tool: .readFile, normalizedArguments: normalizedArguments, fact: .requestedWindowOutsideFile,
                     returnedTextSHA256: Policy.wireDigest(returnedText))
    }

    /// - Input: the normalized tool and actual dispatch argument map.
    /// - Output: conservative typed read identity or nil.
    /// - What: no path inference or non-local/unsupported argument promotion.
    /// - Dependencies: OrdinaryRepeatReadPolicy.readKey.
    private static func readKey(_ tool: WebEmulatedTool, _ arguments: [String: String]) -> Policy.ReadKey? {
        Policy.readKey(for: .init(name: tool.rawValue, arguments: NativeToolCall.jsonArguments(arguments)))
    }
}

/// Durable digest-only host fact, bound to the enclosing actual call and result.
/// No raw error, path, listing, permission, freshness or successful replay authority.
package struct OrdinaryPhysicalReadFailureReceipt: Equatable, Codable, Sendable {
    package let callKeySHA256: Data
    package let returnedTextSHA256: Data
    package let fact: OrdinaryPhysicalReadFailureFact

    private typealias Policy = OrdinaryRepeatReadPolicy<UUID, UUID>

    /// - Input: exact host observation and original pending native/emulated call/result.
    /// - Output: a failure receipt only if both normalized call and returned bytes agree.
    /// - What: bind typed host fact, never infer success/failure from wire prose.
    /// - Dependencies: existing success key digest algorithm and exact read key.
    package static func verified(observation: OrdinaryPhysicalLocalReadFailureObservation,
                                 call: NativeToolCall, returnedText: String) -> Self? {
        guard let key = Policy.readKey(for: call),
              let dispatched = Policy.readKey(for: .init(name: observation.tool.rawValue,
                  arguments: NativeToolCall.jsonArguments(observation.normalizedArguments))),
              key == dispatched, observation.fact.applies(to: key),
              let digest = OrdinaryPhysicalReadReceipt.keyDigest(key),
              Policy.wireDigest(returnedText) == observation.returnedTextSHA256 else { return nil }
        return .init(callKeySHA256: digest, returnedTextSHA256: observation.returnedTextSHA256,
                     fact: observation.fact)
    }

    /// - Input: exact original stored call and optional actual returned wire text.
    /// - Output: true only for the same checked read identity and non-missing result bytes.
    /// - What: validate stored host fact shape/ownership, not current filesystem state.
    /// - Dependencies: existing success key digest encoding and SHA-256.
    package func matches(call: NativeToolCall, returnedText: String?) -> Bool {
        guard let returnedText, let key = Policy.readKey(for: call), fact.applies(to: key),
              callKeySHA256.count == 32, returnedTextSHA256.count == 32,
              OrdinaryPhysicalReadReceipt.keyDigest(key) == callKeySHA256 else { return false }
        return Policy.wireDigest(returnedText) == returnedTextSHA256
    }
}

private extension OrdinaryPhysicalReadFailureFact {
    /// - Input: an exact conservative stored read key.
    /// - Output: false when a window-specific fact cannot apply to that call.
    /// - What: reject window failures on non-window or directory operations.
    /// - Dependencies: typed read key.
    func applies(to key: OrdinaryRepeatReadPolicy<UUID, UUID>.ReadKey) -> Bool {
        self != .requestedWindowOutsideFile || (key.tool == .readFile && key.offset != nil)
    }
}
