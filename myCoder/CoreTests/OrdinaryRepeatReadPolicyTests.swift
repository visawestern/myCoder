import Foundation
import Testing
@testable import MyCoderCore

private typealias Policy = OrdinaryRepeatReadPolicy<UUID, UUID>
private typealias Wire = OrdinaryWireHistory

@Suite("Cross-turn ordinary local read evidence never authorizes replay")
struct OrdinaryRepeatReadPolicyTests {
    private struct Fixture {
        let session = "synthetic-chat"
        let project = "synthetic-project"
        let directory = "/synthetic/é"
        let storage = UUID()
        let visit = UUID()
        let access = UUID()
        let incarnation = UUID()
        let version = Data("fixture immutable resource revision".utf8)
        let output = "synthetic.txt\n"
        let call = NativeToolCall(id: "call", name: "list_dir", arguments: #"{"path":"Café"}"#)
        let oldOwner: Wire.Owner
        let liveOwner: Wire.Owner
        let oldRevision = Data(repeating: 1, count: 32)
        let liveRevision = Data(repeating: 2, count: 32)

        init() {
            oldOwner = .init(sessionID: "synthetic-chat", userID: "u1", assistantID: "a1", attemptID: UUID())
            liveOwner = .init(sessionID: "synthetic-chat", userID: "u2", assistantID: "a2", attemptID: UUID())
        }

        func scope(sessionID: String? = nil, projectID: String? = nil, root: String? = nil,
                   storage: UUID? = nil, visit: UUID? = nil, access: UUID? = nil) -> Policy.Scope {
            .init(sessionID: sessionID ?? session, projectID: projectID ?? project,
                  directory: root ?? directory, storage: storage ?? self.storage,
                  visit: visit ?? self.visit, accessRevision: access ?? self.access)
        }

        var old: Policy.Request { .init(scope: scope(), owner: oldOwner, authoredRevision: oldRevision) }
        var live: Policy.Request { .init(scope: scope(), owner: liveOwner, authoredRevision: liveRevision) }
        var key: Policy.ReadKey { Policy.readKey(for: call)! }

        func ledger(request: Policy.Request? = nil, current: Bool = true, revision: Int = 4,
                    state: Wire.TurnState = .completed, kind: Wire.ResultKind = .observed,
                    appended: Bool = true, result: String? = nil,
                    duplicateCall: Bool = false, duplicateResult: Bool = false,
                    wireOwner: Wire.Owner? = nil) -> Policy.Ledger {
            let req = request ?? old
            let recorded = Wire.Call(id: call.id, name: call.name, arguments: call.arguments)
            let observation = Wire.Result(callID: call.id, kind: kind, wireText: result ?? output)
            let batch = Wire.NativeBatch(assistant: .init(""),
                calls: duplicateCall ? [recorded, recorded] : [recorded],
                results: duplicateResult ? [observation, observation] : [observation],
                wireWasAppended: appended)
            let turn = Wire.Turn(owner: wireOwner ?? req.owner, state: state, events: [
                .init(ordinal: 0, event: .user(.init("synthetic user"))),
                .init(ordinal: 1, event: .native(batch)),
                .init(ordinal: 2, event: .assistant(.init("synthetic completed"))),
            ])
            return .init(request: req, incarnation: incarnation, revision: revision,
                         isCurrent: current, turn: turn)
        }

        func receipt(request: Policy.Request? = nil, incarnation: UUID? = nil, revision: Int = 4,
                     ordinal: Int = 1, callID: String? = nil, outcome: Policy.PhysicalReadReceipt.Outcome = .successfulPhysicalLocalRead,
                     digest: Data? = nil, resourceVersion: Data? = nil) -> Policy.PhysicalReadReceipt {
            .init(request: request ?? old, incarnation: incarnation ?? self.incarnation,
                  ledgerRevision: revision, eventOrdinal: ordinal, callID: callID ?? call.id,
                  key: key, outcome: outcome, wireResultSHA256: digest ?? Policy.wireDigest(output),
                  resourceVersion: resourceVersion)
        }

        func classify(captured: Policy.Request? = nil, live: Policy.Request? = nil,
                      candidate: NativeToolCall? = nil, ledger: Policy.Ledger? = nil,
                      receipt: Policy.PhysicalReadReceipt? = nil,
                      fresh: Policy.FreshRequest? = nil, freshness: Policy.Freshness? = nil) -> Policy.Decision {
            Policy.classify(captured: captured ?? self.live, live: live ?? self.live, call: candidate ?? call,
                            ledger: ledger, receipt: receipt, fresh: fresh, freshness: freshness)
        }
    }

    @Test("Only typed non-mutating path reads have a key; no shell, MCP, mutation, null, or duplicate keys")
    func closedReadSet() {
        for name in ["Bash", "run_command", "write_file", "git_push", "git_status", "browser_fetch",
                     "mcp__fixture__list_dir", "task", "skill", "lsp"] {
            #expect(Policy.readKey(for: .init(name: name, arguments: #"{"path":"a"}"#)) == nil)
        }
        for arguments in [#"{"path":null}"#, #"{"path":false}"#, #"{"path":3}"#, #"{"path":""}"#,
                          #"{"path":"a\u0000b"}"#, #"{"path":null,"path":"a"}"#,
                          #"{"path":"a","path":"b"}"#, #"{"path":"plan://a"}"#, #"{"path":"a","unknown":"x"}"#] {
            #expect(Policy.readKey(for: .init(name: "list_dir", arguments: arguments)) == nil)
        }
        #expect(Policy.readKey(for: .init(name: "read_file", arguments: "{}")) == nil)
        #expect(Policy.readKey(for: .init(name: "read_file", arguments: #"{"path":"a","offset":false}"#)) == nil)
        #expect(Policy.readKey(for: .init(name: "read_file", arguments: #"{"path":"a","offset":1.1}"#)) == nil)
        #expect(Policy.readKey(for: .init(name: "read_file", arguments: #"{"path":"a","limit":0}"#)) == nil)
    }

    @Test("Exact byte path and exact read window identity; omitted root equals literal dot")
    func keysAreLiteral() {
        let a = Policy.readKey(for: .init(name: "LS", arguments: #"{"path":"e\u0301"}"#))
        let b = Policy.readKey(for: .init(name: "list_dir", arguments: #"{"path":"é"}"#))
        #expect(a != nil && b != nil && a != b)
        let root = Policy.readKey(for: .init(name: "list_dir", arguments: "{}"))
        #expect(root != nil && root == Policy.readKey(for: .init(name: "LS", arguments: #"{"path":"."}"#)))
        #expect(Policy.readKey(for: .init(name: "Read", arguments: #"{"path":"a","offset":1,"limit":"5"}"#))
            == Policy.readKey(for: .init(name: "read_file", arguments: #"{"path":"a","offset":"1","limit":5}"#)))
        #expect(Policy.readKey(for: .init(name: "Read", arguments: #"{"path":"a"}"#))
            != Policy.readKey(for: .init(name: "read_file", arguments: #"{"path":"a","offset":1}"#)))
    }

    @Test("Historical listing receipt accepts exact existing path alias semantics but refuses ambiguous or unknown inputs")
    func canonicalDirectoryReceiptAliases() throws {
        let literal = " โฟลเดอร์ 'A' \"B\" e\u{0301} "
        let canonical = NativeToolCall(name: "list_dir", arguments: NativeToolCall.jsonArguments(["path": literal]))
        let key = try #require(Policy.readKey(for: canonical))
        #expect(key.path == Data(literal.utf8))
        let observation = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .listDir,
            normalizedArguments: ["path": literal], returnedText: "synthetic.fixture"))
        let canonicalReceipt = try #require(OrdinaryPhysicalReadReceipt.verified(observation: observation,
            call: canonical, returnedText: "synthetic.fixture"))
        let aliases = ["file_path", "filepath", "file", "filename", "target_file", "target",
                       "dir", "directory", "folder", "location", "FILE-PATH", "PATH"]
        let accepted = aliases.map { [$0: literal] } + [["path": literal, "dir": literal]]
        for arguments in accepted {
            let call = NativeToolCall(name: "LS", arguments: NativeToolCall.jsonArguments(arguments))
            #expect(Policy.readKey(for: call) == key)
            #expect(OrdinaryPhysicalReadReceipt.verified(observation: observation, call: call,
                returnedText: "synthetic.fixture") == canonicalReceipt)
            #expect(canonicalReceipt.matches(call: call, returnedText: "synthetic.fixture"))
        }
        let root = Policy.readKey(for: .init(name: "list_dir", arguments: "{}"))
        #expect(root != nil && root == Policy.readKey(for: .init(name: "LS", arguments: #"{"directory":"."}"#)))
        let refused = [
            #"{"folder":null}"#, #"{"folder":false}"#, #"{"folder":3}"#,
            #"{"folder":[]}"#, #"{"folder":{}}"#, #"{"folder":""}"#, #"{"folder":"\u0000"}"#,
            #"{"folder":"x","folder":"x"}"#, #"{"folder":null,"folder":"x"}"#,
            #"{"folder":"x","FOLDER":"x"}"#, #"{"path":"x","p\u0061th":"x"}"#,
            #"{"path":"x","dir":"y"}"#, #"{"path":"e\u0301","dir":"é"}"#,
            #"{"path":"x","dir":null}"#, #"{"folder":"plan://fake"}"#,
            #"{"folder":"x","unknown":"y"}"#, #"{"limit":5}"#,
        ]
        for args in refused {
            let call = NativeToolCall(name: "list_dir", arguments: args)
            #expect(Policy.readKey(for: call) == nil)
            #expect(OrdinaryPhysicalReadReceipt.verified(observation: observation, call: call,
                returnedText: "synthetic.fixture") == nil)
            #expect(!canonicalReceipt.matches(call: call, returnedText: "synthetic.fixture"))
        }
        let changed = NativeToolCall(name: "list_dir", arguments:
            NativeToolCall.jsonArguments(["folder": literal.trimmingCharacters(in: .whitespaces)]))
        #expect(Policy.readKey(for: changed) != key)
        #expect(!canonicalReceipt.matches(call: changed, returnedText: "synthetic.fixture"))
        #expect(Policy.readKey(for: .init(name: "read_file", arguments: #"{"file_path":"x"}"#)) == nil)
        #expect(Policy.readKey(for: .init(name: "read_file", arguments: #"{"path":"x","dir":"x"}"#)) == nil)
    }

    @Test("Prior observed wire text without a physical success receipt is unknown; verified past is not current")
    func noInferredSuccess() {
        let f = Fixture()
        #expect(f.classify(ledger: f.ledger()) == .noVerifiedPriorRead)
        #expect(f.classify(receipt: f.receipt()) == .noVerifiedPriorRead)
        #expect(f.classify(ledger: f.ledger(), receipt: f.receipt()) == .verifiedHistoryOnly)
        let outcomes: [Policy.PhysicalReadReceipt.Outcome] = [.failed, .denied, .cancelled, .cached, .unknown]
        for outcome in outcomes {
            #expect(f.classify(ledger: f.ledger(), receipt: f.receipt(outcome: outcome)) == .noVerifiedPriorRead)
        }
        let kinds: [Wire.ResultKind] = [.denied, .cachedReplay, .repeatBlocked, .cancelled, .unresolved]
        for resultKind in kinds {
            #expect(f.classify(ledger: f.ledger(kind: resultKind), receipt: f.receipt()) == .noVerifiedPriorRead)
        }
    }

    @Test("Only current exact ledger revision, row incarnation, attempt, ordinal, result and committed batch qualify")
    func exactLedgerBoundary() {
        let f = Fixture()
        let receipt = f.receipt()
        for ledger in [f.ledger(current: false), f.ledger(revision: 5), f.ledger(state: .interrupted),
                       f.ledger(state: .failed), f.ledger(appended: false), f.ledger(result: "different"),
                       f.ledger(duplicateCall: true), f.ledger(duplicateResult: true),
                       f.ledger(wireOwner: f.liveOwner)] {
            #expect(f.classify(ledger: ledger, receipt: receipt) == .noVerifiedPriorRead)
        }
        for bad in [f.receipt(incarnation: UUID()), f.receipt(ordinal: 2), f.receipt(callID: "another"),
                    f.receipt(revision: 3), f.receipt(request: f.live), f.receipt(digest: Data())] {
            #expect(f.classify(ledger: f.ledger(), receipt: bad) == .noVerifiedPriorRead)
        }
    }

    @Test("A→B→A, changed storage, exact Unicode scope, project, access, and authored revision revoke prior reuse")
    func ownerAndABA() {
        let f = Fixture()
        let liveB = Policy.Request(scope: f.scope(projectID: "B", visit: UUID()),
                                   owner: f.liveOwner, authoredRevision: f.liveRevision)
        let backA = Policy.Request(scope: f.scope(visit: UUID()),
                                   owner: f.liveOwner, authoredRevision: f.liveRevision)
        #expect(f.classify(captured: f.live, live: liveB, ledger: f.ledger(), receipt: f.receipt()) == .staleRequest)
        #expect(f.classify(captured: f.live, live: backA, ledger: f.ledger(), receipt: f.receipt()) == .staleRequest)
        for scope in [f.scope(visit: UUID()), f.scope(storage: UUID()), f.scope(access: UUID()),
                      f.scope(root: "/synthetic/e\u{301}"), f.scope(projectID: "other")] {
            let changed = Policy.Request(scope: scope, owner: f.liveOwner, authoredRevision: f.liveRevision)
            #expect(f.classify(captured: changed, live: changed, ledger: f.ledger(), receipt: f.receipt()) == .noVerifiedPriorRead)
        }
        let editedOwner = Wire.Owner(sessionID: f.session, userID: f.oldOwner.userID,
                                     assistantID: "new-assistant", attemptID: UUID())
        let edited = Policy.Request(scope: f.scope(), owner: editedOwner, authoredRevision: Data(repeating: 3, count: 32))
        #expect(f.classify(captured: edited, live: edited, ledger: f.ledger(), receipt: f.receipt()) == .noVerifiedPriorRead)
    }

    @Test("Exact live physical-resource freshness may make reuse eligible, but mismatch stays historical only")
    func freshnessCannotBeInferred() {
        let f = Fixture()
        let matching = Policy.Freshness(request: f.live, key: f.key, verifiedLocalResourceVersion: f.version)
        let changed = Policy.Freshness(request: f.live, key: f.key, verifiedLocalResourceVersion: Data("new".utf8))
        #expect(f.classify(ledger: f.ledger(), receipt: f.receipt(resourceVersion: f.version), freshness: matching)
            == .verifiedReadEligibleAfterNormalGate)
        #expect(f.classify(ledger: f.ledger(), receipt: f.receipt(resourceVersion: f.version), freshness: changed)
            == .verifiedHistoryOnly)
        #expect(f.classify(ledger: f.ledger(), receipt: f.receipt(), freshness: matching) == .verifiedHistoryOnly)
        #expect(f.classify(ledger: f.ledger(), receipt: f.receipt(resourceVersion: f.version)) == .verifiedHistoryOnly)
    }

    @Test("Current explicitly bound fresh read selects ordinary gate even without prior result; stale refresh does not")
    func explicitRefresh() {
        let f = Fixture()
        let fresh = Policy.FreshRequest(request: f.live, key: f.key)
        #expect(f.classify(fresh: fresh) == .explicitFreshReadThroughNormalGate)
        let matching = Policy.Freshness(request: f.live, key: f.key, verifiedLocalResourceVersion: f.version)
        #expect(f.classify(ledger: f.ledger(), receipt: f.receipt(resourceVersion: f.version),
                           fresh: fresh, freshness: matching) == .explicitFreshReadThroughNormalGate)
        let old = Policy.FreshRequest(request: f.old, key: f.key)
        #expect(f.classify(ledger: f.ledger(), receipt: f.receipt(), fresh: old) == .staleRequest)
        let otherCall = NativeToolCall(name: "list_dir", arguments: #"{"path":"other"}"#)
        #expect(f.classify(candidate: otherCall, fresh: fresh) == .staleRequest)
        #expect(f.classify(candidate: .init(name: "run_command", arguments: #"{"command":"fixture"}"#), fresh: fresh)
            == .unrelatedOrInvalidRead)
    }
}
