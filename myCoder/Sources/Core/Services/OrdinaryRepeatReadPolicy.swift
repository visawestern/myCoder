import Foundation
import CryptoKit

/// A denial-only classifier for considering earlier *local read* results in
/// ordinary mode. It is not a dispatcher or an approval grant. A normal
/// model-requested action still goes through the normal tool/approval route.
package enum OrdinaryRepeatReadPolicy<StorageStamp: Equatable & Sendable, VisitStamp: Equatable & Sendable> {
    package struct Scope: Equatable, Sendable {
        package let sessionID: String
        package let projectID: String
        package let directory: String
        package let storage: StorageStamp
        package let visit: VisitStamp
        package let accessRevision: UUID

        package init(sessionID: String, projectID: String, directory: String,
                     storage: StorageStamp, visit: VisitStamp, accessRevision: UUID) {
            self.sessionID = sessionID
            self.projectID = projectID
            self.directory = directory
            self.storage = storage
            self.visit = visit
            self.accessRevision = accessRevision
        }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            OrdinaryRepeatReadPolicy.sameBytes(lhs.sessionID, rhs.sessionID)
                && OrdinaryRepeatReadPolicy.sameBytes(lhs.projectID, rhs.projectID)
                && OrdinaryRepeatReadPolicy.sameBytes(lhs.directory, rhs.directory) && lhs.storage == rhs.storage
                && lhs.visit == rhs.visit && lhs.accessRevision == rhs.accessRevision
        }

        fileprivate var isValid: Bool {
            OrdinaryRepeatReadPolicy.validID(sessionID) && OrdinaryRepeatReadPolicy.validID(projectID)
                && OrdinaryRepeatReadPolicy.validID(directory)
        }
    }

    /// Captured from the actual human row and send, not from model prose.
    package struct Request: Equatable, Sendable {
        package let scope: Scope
        package let owner: OrdinaryWireHistory.Owner
        /// Exact H05 authored body/attachment digest; attempts are separately bound.
        package let authoredRevision: Data

        package init(scope: Scope, owner: OrdinaryWireHistory.Owner, authoredRevision: Data) {
            self.scope = scope
            self.owner = owner
            self.authoredRevision = authoredRevision
        }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.scope == rhs.scope && OrdinaryRepeatReadPolicy.sameOwner(lhs.owner, rhs.owner)
                && lhs.authoredRevision == rhs.authoredRevision
        }

        fileprivate var isValid: Bool {
            scope.isValid && OrdinaryRepeatReadPolicy.sameBytes(owner.sessionID, scope.sessionID)
                && OrdinaryRepeatReadPolicy.validID(owner.userID) && OrdinaryRepeatReadPolicy.validID(owner.assistantID)
                && !OrdinaryRepeatReadPolicy.sameBytes(owner.userID, owner.assistantID) && authoredRevision.count == 32
        }
    }

    /// Conservative typed subset. Unrecognized argument shapes are not
    /// candidates for automatic cross-turn reuse, even at Full access.
    package struct ReadKey: Equatable, Sendable {
        package let tool: WebEmulatedTool
        package let path: Data
        package let offset: Int?
        package let limit: Int?

        fileprivate init(tool: WebEmulatedTool, path: Data, offset: Int?, limit: Int?) {
            self.tool = tool
            self.path = path
            self.offset = offset
            self.limit = limit
        }
    }

    /// Actual durable owner and CAS revision, supplied by the storage adapter
    /// after a successful exact live read (not an arbitrary old snapshot).
    package struct Ledger: Sendable {
        package let request: Request
        package let incarnation: UUID
        package let revision: Int
        package let isCurrent: Bool
        package let turn: OrdinaryWireHistory.Turn

        package init(request: Request, incarnation: UUID, revision: Int, isCurrent: Bool,
                     turn: OrdinaryWireHistory.Turn) {
            self.request = request
            self.incarnation = incarnation
            self.revision = revision
            self.isCurrent = isCurrent
            self.turn = turn
        }
    }

    /// A receipt independently minted at the *physical* successful local read
    /// boundary and bound to the committed ledger revision. A wire
    /// ResultKind.observed, successful-looking prose, or cached output alone
    /// must never be used to construct this receipt.
    package struct PhysicalReadReceipt: Sendable {
        package enum Outcome: Equatable, Sendable { case successfulPhysicalLocalRead, failed, denied, cancelled, cached, unknown }
        package let request: Request
        package let incarnation: UUID
        package let ledgerRevision: Int
        package let eventOrdinal: Int
        package let callID: String
        package let key: ReadKey
        package let outcome: Outcome
        package let wireResultSHA256: Data
        /// Exact source identity and resource version from a trustworthy host
        /// source. A DB revision, mtime, or guessed equality is not sufficient.
        /// Nil is normal for reads lacking that resource guarantee.
        package let resourceVersion: Data?

        package init(request: Request, incarnation: UUID, ledgerRevision: Int,
                     eventOrdinal: Int, callID: String, key: ReadKey, outcome: Outcome,
                     wireResultSHA256: Data, resourceVersion: Data?) {
            self.request = request
            self.incarnation = incarnation
            self.ledgerRevision = ledgerRevision
            self.eventOrdinal = eventOrdinal
            self.callID = callID
            self.key = key
            self.outcome = outcome
            self.wireResultSHA256 = wireResultSHA256
            self.resourceVersion = resourceVersion
        }
    }

    /// Exact host confirmation of a current human request to perform the read
    /// anew. This is NOT inferred from an assistant/tool message or previous
    /// approval. It selects only the normal dispatch path, not an allowance.
    package struct FreshRequest: Sendable {
        package let request: Request
        package let key: ReadKey

        package init(request: Request, key: ReadKey) {
            self.request = request
            self.key = key
        }
    }

    /// Optional current proof of both local boundary and exact unchanged
    /// resource version. Rechecking live tool access remains independently
    /// required; the classifier never reads the filesystem itself.
    package struct Freshness: Sendable {
        package let request: Request
        package let key: ReadKey
        package let verifiedLocalResourceVersion: Data

        package init(request: Request, key: ReadKey, verifiedLocalResourceVersion: Data) {
            self.request = request
            self.key = key
            self.verifiedLocalResourceVersion = verifiedLocalResourceVersion
        }
    }

    package enum Decision: Equatable, Sendable {
        case unrelatedOrInvalidRead
        case staleRequest
        case explicitFreshReadThroughNormalGate
        case noVerifiedPriorRead
        /// Only historical context, never a live result or permission.
        case verifiedHistoryOnly
        /// Possible to avoid another physical read after ordinary reauthorization.
        case verifiedReadEligibleAfterNormalGate
    }

    /// - Input: exact typed native/emulated JSON from the actual call.
    /// - Output: a conservative exact key, or nil for unsupported arguments/tools.
    /// - What: supports only list_dir/read_file; keeps literal UTF-8 path bytes,
    ///   distinct omitted vs explicit invalid values and read windows.
    /// - Dependencies: NativeToolCall.structuredArguments, canonical tool names.
    package static func readKey(for call: NativeToolCall) -> ReadKey? {
        guard let canonical = WebToolProtocolEmulator.canonicalToolName(call.name),
              let tool = WebEmulatedTool(rawValue: canonical), tool == .listDir || tool == .readFile,
              !ListDirectoryPathArguments.hasRepeatedPathKey(inJSON: call.arguments),
              let args = call.structuredArguments() else { return nil }
        if tool == .listDir { return listDirectoryKey(args) }
        // read_file continues to require its exact conservative typed schema.
        let allowed: Set<String> = ["path", "offset", "limit"]
        guard args.keys.allSatisfy({ allowed.contains($0) }),
              case .string(let path)? = args["path"], validID(path),
              !PlanWorkspacePath.isVirtual(path) else { return nil }
        let offset = positiveInteger(args["offset"])
        let limit = positiveInteger(args["limit"])
        guard args["offset"] == nil || offset != nil, args["limit"] == nil || limit != nil else { return nil }
        return .init(tool: tool, path: Data(path.utf8), offset: offset, limit: limit)
    }

    /// - Input: Typed list_dir arguments after raw duplicate-key detection.
    /// - Output: Canonical byte-exact historical proof key, or nil.
    /// - What: Share the existing strict path admission semantics; only known aliases,
    ///   agreeing valid string values or intentional omission qualify. Never guess paths.
    /// - Dependencies: ListDirectoryPathArguments.project, violation, normalized.
    private static func listDirectoryKey(_ args: [String: JSONValue]) -> ReadKey? {
        guard args.keys.allSatisfy(ListDirectoryPathArguments.isPathAlias) else { return nil }
        let projected = ListDirectoryPathArguments.project(args)
        guard ListDirectoryPathArguments.violation(projected) == nil,
              let path = ListDirectoryPathArguments.normalized(projected)["path"],
              validID(path), !PlanWorkspacePath.isVirtual(path) else { return nil }
        return .init(tool: .listDir, path: Data(path.utf8), offset: nil, limit: nil)
    }

    /// - Input: captured/live request owners, current typed call, optional prior
    ///   durable evidence and host-only explicit request or resource witness.
    /// - Output: classification only, no tool call/approval/result replay.
    /// - What: prevents automatic cross-owner, A→B→A, changed request or
    ///   unknown-result reuse; explicit refresh always goes through the gate.
    /// - Dependencies: readKey, verifiedPrior.
    package static func classify(captured: Request, live: Request, call: NativeToolCall,
                                 ledger: Ledger? = nil, receipt: PhysicalReadReceipt? = nil,
                                 fresh: FreshRequest? = nil, freshness: Freshness? = nil) -> Decision {
        guard captured.isValid, captured == live else { return .staleRequest }
        guard let key = readKey(for: call) else { return .unrelatedOrInvalidRead }
        if let fresh {
            guard fresh.request == live, fresh.key == key else { return .staleRequest }
            return .explicitFreshReadThroughNormalGate
        }
        guard let ledger, let receipt, ledger.request.scope == live.scope,
              ledger.request.owner.attemptID != live.owner.attemptID,
              verifiedPrior(ledger, receipt: receipt, key: key) else { return .noVerifiedPriorRead }
        // Editing an earlier human row changes the meaning of its attempt.
        if sameBytes(ledger.request.owner.userID, live.owner.userID),
           ledger.request.authoredRevision != live.authoredRevision { return .noVerifiedPriorRead }
        // A historical physical observation does not prove current external
        // world state. An exact source-specific freshness proof is optional;
        // do not re-execute a previous action to manufacture it.
        guard let freshness, freshness.request == live, freshness.key == key,
              let old = receipt.resourceVersion, !old.isEmpty,
              old == freshness.verifiedLocalResourceVersion else { return .verifiedHistoryOnly }
        return .verifiedReadEligibleAfterNormalGate
    }

    /// - Input: One candidate ledger, its host read receipt and current exact read key.
    /// - Output: True only for a complete, matching prior native call and result.
    /// - What: Verify persisted attempt, checkpoint, ordinal, tool identity and output digest without claiming resource freshness.
    /// - Dependencies: OrdinaryWireHistory, readKey, wireDigest.
    private static func verifiedPrior(_ ledger: Ledger, receipt: PhysicalReadReceipt, key: ReadKey) -> Bool {
        let turn = ledger.turn
        guard ledger.isCurrent, ledger.revision >= 0, ledger.request.isValid,
              sameOwner(ledger.request.owner, turn.owner), turn.version == OrdinaryWireHistory.Turn.currentVersion,
              turn.state == .completed,
              receipt.request == ledger.request, receipt.incarnation == ledger.incarnation,
              receipt.ledgerRevision == ledger.revision, receipt.key == key,
              receipt.outcome == .successfulPhysicalLocalRead, validID(receipt.callID),
              turn.events.indices.contains(receipt.eventOrdinal),
              turn.events.enumerated().allSatisfy({ $0.offset == $0.element.ordinal }),
              case .user(_)? = turn.events.first?.event else { return false }
        // Native wire evidence is typed; old rendered-history rows are not.
        // A future adapter may support exact emulated receipts without inferring
        // physical success, but this initial classifier deliberately doesn't.
        guard case .native(let batch) = turn.events[receipt.eventOrdinal].event, batch.wireWasAppended else {
            return false
        }
        // A malformed batch is not an eligible persisted observation.
        let allCallIDs = batch.calls.map { Data($0.id.utf8) }
        let allResultIDs = batch.results.map { Data($0.callID.utf8) }
        guard allCallIDs.count == Set(allCallIDs).count, allResultIDs.count == Set(allResultIDs).count,
              Set(allCallIDs) == Set(allResultIDs) else { return false }
        let calls = batch.calls.filter { sameBytes($0.id, receipt.callID) }
        let results = batch.results.filter { sameBytes($0.callID, receipt.callID) }
        guard calls.count == 1, results.count == 1,
              readKey(for: calls[0].nativeCall) == key,
              results[0].kind == .observed, let text = results[0].wireText else { return false }
        return wireDigest(text) == receipt.wireResultSHA256
    }

    /// - Input: Exact returned wire text.
    /// - Output: SHA-256 of its UTF-8 bytes.
    /// - What: Bind receipt to exact returned bytes without retaining source content.
    /// - Dependencies: CryptoKit SHA256.
    package static func wireDigest(_ text: String) -> Data {
        Data(SHA256.hash(data: Data(text.utf8)))
    }

    /// - Input: Two Swift strings.
    /// - Output: True only for identical UTF-8 bytes.
    /// - What: Reject canonically equivalent but distinct path and owner spellings.
    /// - Dependencies: String.UTF8View.
    private static func sameBytes(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    /// - Input: Two wire attempt owners.
    /// - Output: True when attempt and every identity field match exactly.
    /// - What: Compare UUID and byte-exact chat, user and assistant IDs.
    /// - Dependencies: OrdinaryWireHistory.Owner, sameBytes.
    private static func sameOwner(_ a: OrdinaryWireHistory.Owner, _ b: OrdinaryWireHistory.Owner) -> Bool {
        a.attemptID == b.attemptID && sameBytes(a.sessionID, b.sessionID)
            && sameBytes(a.userID, b.userID) && sameBytes(a.assistantID, b.assistantID)
    }

    /// - Input: A candidate identity or path string.
    /// - Output: True for a nonempty value without NUL.
    /// - What: Reject absent and embedded-NUL identifiers before matching.
    /// - Dependencies: String.UTF8View.
    private static func validID(_ candidate: String) -> Bool {
        !candidate.isEmpty && !candidate.utf8.contains(0)
    }

    /// - Input: Optional typed native JSON argument.
    /// - Output: An exactly representable positive integer, or nil.
    /// - What: Validate read window numeric and decimal-string arguments without guessing.
    /// - Dependencies: JSONValue, Int.
    private static func positiveInteger(_ value: JSONValue?) -> Int? {
        let integer: Int?
        switch value {
        case .number(let n)?: integer = Int(exactly: n)
        case .string(let s)?:
            guard !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            integer = Int(s)
        default: return nil
        }
        guard let integer, integer > 0, integer <= 9_007_199_254_740_991 else { return nil }
        return integer
    }
}
