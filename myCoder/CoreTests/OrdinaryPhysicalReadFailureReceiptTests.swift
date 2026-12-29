import Foundation
import Testing
import MyCoderCore

@Suite("Typed actual local read failure facts")
struct OrdinaryPhysicalReadFailureReceiptTests {
    private typealias Fact = OrdinaryPhysicalReadFailureFact
    private typealias Observation = OrdinaryPhysicalLocalReadFailureObservation
    private typealias Receipt = OrdinaryPhysicalReadFailureReceipt

    @Test("Only native error codes determine retry category; unknown prose stays unknown")
    func typedClassification() throws {
        let cases: [(POSIXErrorCode, Fact, Fact.Category)] = [
            (.ENOENT, .pathMissing, .deterministic), (.ENOTDIR, .notDirectory, .deterministic),
            (.EISDIR, .targetIsDirectory, .deterministic), (.EINVAL, .invalidPath, .deterministic),
            (.EILSEQ, .invalidEncoding, .deterministic), (.EACCES, .filesystemAccessDenied, .denied),
            (.EPERM, .filesystemAccessDenied, .denied), (.EAGAIN, .temporarilyBusy, .transient),
            (.EBUSY, .temporarilyBusy, .transient), (.EINTR, .temporarilyInterrupted, .transient),
            (.ETIMEDOUT, .temporarilyTimedOut, .transient), (.EMFILE, .temporarilyResourceExhausted, .transient),
            (.EIO, .failedUnknown, .unknown)
        ]
        for (code, expected, category) in cases {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue),
                                userInfo: [NSLocalizedDescriptionKey: "synthetic unrelated description"])
            let actual = try #require(Fact.fromIOFailure(error))
            #expect(actual == expected && actual.category == category)
        }
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain,
                code: Int(POSIXErrorCode.EAGAIN.rawValue))])
        #expect(Fact.fromIOFailure(wrapped) == .temporarilyBusy)
        let permission = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        #expect(Fact.fromIOFailure(permission) == .filesystemAccessDenied)
        let encoding = NSError(domain: NSCocoaErrorDomain, code: NSFileReadInapplicableStringEncodingError)
        #expect(Fact.fromIOFailure(encoding) == .invalidEncoding)
        let hostUnknown = NSError(domain: "synthetic-unrecognized", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "ENOENT timeout permission denied"])
        #expect(Fact.fromIOFailure(hostUnknown) == .failedUnknown)
        #expect(Fact.fromIOFailure(CancellationError()) == nil)
        #expect(Fact.fromIOFailure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)) == nil)
        let cancelled = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ECANCELED.rawValue))
        #expect(Fact.fromIOFailure(cancelled) == nil)
        #expect(Fact.fromIOFailure(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
            userInfo: [NSUnderlyingErrorKey: cancelled])) == nil)
    }

    @Test("A failure receipt binds normalized call and exact returned bytes without new access")
    func receiptBinding() throws {
        let result = "ok-looking synthetic result text"
        let observation = try #require(Observation.failedIO(tool: .listDir, normalizedArguments: ["path": "abc"],
            error: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EAGAIN.rawValue)),
            returnedText: result))
        let call = NativeToolCall(id: "c", name: "list_dir", arguments: #"{"path":"abc"}"#)
        let receipt = try #require(Receipt.verified(observation: observation, call: call, returnedText: result))
        #expect(receipt.fact.category == .transient)
        #expect(receipt.matches(call: call, returnedText: result))
        #expect(!receipt.matches(call: call, returnedText: nil))
        #expect(!receipt.matches(call: call, returnedText: result + " "))
        let wrong = NativeToolCall(id: "c", name: "list_dir", arguments: #"{"path":"other"}"#)
        #expect(!receipt.matches(call: wrong, returnedText: result))
        #expect(Receipt.verified(observation: observation, call: wrong, returnedText: result) == nil)
        #expect(Receipt.verified(observation: observation, call: call, returnedText: result + " ") == nil)
        let encoded = try JSONEncoder().encode(receipt)
        #expect(try JSONDecoder().decode(Receipt.self, from: encoded) == receipt)
        let fields = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(fields.keys) == ["callKeySHA256", "returnedTextSHA256", "fact"])
        #expect(Observation.failedIO(tool: .writeFile, normalizedArguments: ["path": "abc"],
            error: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EIO.rawValue)),
            returnedText: result) == nil)
    }

    @Test("Line window failure is typed, while genuine file content that looks like an error remains successful")
    func typedWindow() throws {
        let arguments = ["path": "file.txt", "offset": "9"]
        let output = "arbitrary synthetic text"
        #expect(Observation.failedWindow(normalizedArguments: arguments, offset: 8,
                                         actualLineCount: 3, returnedText: output) == nil)
        #expect(Observation.failedWindow(normalizedArguments: arguments, offset: 9,
                                         actualLineCount: 9, returnedText: output) == nil)
        let observation = try #require(Observation.failedWindow(normalizedArguments: arguments, offset: 9,
                                                               actualLineCount: 3, returnedText: output))
        let call = NativeToolCall(id: "c", name: "read_file", arguments: #"{"path":"file.txt","offset":9}"#)
        let failure = try #require(Receipt.verified(observation: observation, call: call, returnedText: output))
        #expect(failure.fact == .requestedWindowOutsideFile)
        let content = "error: this is genuine file content"
        let successObservation = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .readFile,
            normalizedArguments: ["path": "file.txt"], returnedText: content))
        let full = NativeToolCall(id: "r", name: "read_file", arguments: #"{"path":"file.txt"}"#)
        #expect(OrdinaryPhysicalReadReceipt.verified(observation: successObservation, call: full, returnedText: content) != nil)
        #expect(!failure.matches(call: full, returnedText: output))
    }

    @Test("Old observed wire results decode without invented host failure provenance")
    func legacyObservedRemainsUnknown() throws {
        let bytes = Data(#"{"callID":"c","kind":"observed","wireText":"error: timeout"}"#.utf8)
        let result = try JSONDecoder().decode(OrdinaryWireHistory.Result.self, from: bytes)
        #expect(result.wireText == "error: timeout" && result.physicalRead == nil && result.physicalReadFailure == nil)
        let empty = OrdinaryWireHistory.Result(callID: "c", kind: .observed, wireText: "")
        #expect(empty.physicalReadFailure == nil && empty.wireText == "")
    }
}
