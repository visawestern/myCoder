import Foundation
import MyCoderCore
import MyCoderStorage

/// Host-only terminal evidence. A model result string never constructs this receipt.
struct ExpectedTaskTerminalEvidence: Sendable {
    let childID: String
    let text: String
    let receipt: ExpectedTaskChildTerminalReceipt
}

typealias ExpectedTaskTerminalEvidenceSink = @MainActor @Sendable (ExpectedTaskTerminalEvidence) -> Void

/// Main-actor owner for one checked expected-task child, its physical request fence and durable replies.
@MainActor
final class ExpectedTaskChildExecution {
    let witness: ExpectedTaskChildWitness
    private let database: DatabaseBridge
    private let originalAuthorization: DirectRequestDispatch.Authorization
    private var lastReply: ExpectedTaskChildReplyReceipt?
    private var lastReplyText: String?
    private var successfulTerminal: ExpectedTaskChildTerminalReceipt?
    private var persistenceFailed = false
    private var retired = false

    init(witness: ExpectedTaskChildWitness, database: DatabaseBridge,
         authorize: @escaping DirectRequestDispatch.Authorization) {
        self.witness = witness
        self.database = database
        self.originalAuthorization = authorize
    }

    /// - Input: no new owner.
    /// - Output: true only when the captured task and original child are both still current.
    /// - What: a failed append or parent/child retirement denies every later physical request.
    /// - Dependencies: request authorization and exact child storage receipt.
    func current() -> Bool {
        guard !retired, !Task.isCancelled, !persistenceFailed else { return false }
        do {
            try originalAuthorization()
            guard try database.db.isExpectedTaskChildCurrent(witness) else {
                retired = true
                return false
            }
            return true
        } catch {
            retired = true
            return false
        }
    }

    /// - Input: this immutable child binding.
    /// - Output: the physical POST/tool authorization, not a recaptured visible route.
    /// - What: call at the actual dispatch boundary.
    /// - Dependencies: current.
    nonisolated func authorization() -> DirectRequestDispatch.Authorization {
        { guard self.current() else { throw CancellationError() } }
    }

    /// - Input: actual returned provider content.
    /// - Output: nothing or a committed-response error.
    /// - What: verify both sides and retain the exact durable assistant row for terminal success.
    /// - Dependencies: atomic expected-task child reply append.
    func appendReply(_ text: String) throws {
        guard current() else { throw CancellationError() }
        do {
            lastReply = try database.db.appendExpectedTaskChildReply(text, child: witness)
            lastReplyText = text
        } catch {
            persistenceFailed = true
            throw error
        }
        guard current() else { throw CancellationError() }
    }

    /// - Input: observed tool and result.
    /// - Output: failure retires this child before another request or terminal success.
    /// - What: event handlers cannot ignore a failed durable evidence append.
    /// - Dependencies: atomic expected-task child tool append.
    func appendTool(name: String, callID: String, result: String) {
        guard current() else {
            persistenceFailed = true
            return
        }
        do { try database.db.appendExpectedTaskChildTool(name: name, callID: callID, result: result, child: witness) }
        catch { persistenceFailed = true }
    }

    /// - Input: observed nested outcome.
    /// - Output: true only for a real committed matching terminal state, and same reply on success.
    /// - What: stale result never writes done or borrows a replacement child; a failed cleanup is not success.
    /// - Dependencies: expected-task child terminal CAS and post-notification receipt.
    func settle(failed: Bool) -> Bool {
        successfulTerminal = nil
        let terminalFailed = failed || !current()
        do {
            let receipt = try database.db.settleExpectedTaskChild(witness, failed: terminalFailed, reply: lastReply)
            NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
            guard failed == terminalFailed else { return false }
            if !failed { try originalAuthorization() }
            guard try database.db.isExpectedTaskChildTerminalCurrent(receipt) else { return false }
            if !failed { successfulTerminal = receipt }
            return true
        } catch { return false }
    }

    /// - Input: host-owned one-use sink, never caller-supplied report text.
    /// - Output: true only for a still-current committed successful child receipt.
    /// - What: carry the physical terminal proof with its actual last saved reply; never reuse it.
    /// - Dependencies: same original authorization, exact child terminal read and captured receipt.
    func deliverSuccessfulTerminalEvidence(to sink: ExpectedTaskTerminalEvidenceSink) -> Bool {
        guard let receipt = successfulTerminal, let text = lastReplyText else { return false }
        successfulTerminal = nil
        guard !Task.isCancelled else { return false }
        do {
            try originalAuthorization()
            guard try database.db.isExpectedTaskChildTerminalCurrent(receipt) else { return false }
            sink(.init(childID: witness.childID, text: text, receipt: receipt))
            return true
        } catch { return false }
    }
}

extension SubagentRunner {
    /// - Input: original expected-task owner and its independently generated worker assignment.
    /// - Output: newly committed child+context, or nil before any provider request.
    /// - What: expected-task children use explicit DB and actual stored parent, never the legacy best-effort create.
    /// - Dependencies: checked child creation and physical owner authorization.
    @MainActor static func makeExpectedTaskChild(description: String, prompt: String, context: Context)
        -> (ChatSession, Context)? {
        guard context.capturedGuidance == nil,
              let owner = context.expectedTaskChildOwner, let database = context.requestDatabase,
              let authorize = context.requestAuthorization,
              owner.scope.owner.sessionID.utf8.elementsEqual(context.parentSessionID.utf8),
              owner.scope.owner.storedProjectID.utf8.elementsEqual(context.projectKey.utf8),
              owner.scope.owner.storedDirectory.utf8.elementsEqual(context.directory.utf8),
              case .openAICompatible(_, _, let model) = context.transport, !model.isEmpty,
              expectedTaskWorkerRootMatches(owner: owner, context: context)
        else { return nil }
        do {
            try authorize()
            let (child, witness) = try database.db.createExpectedTaskChild(owner: owner,
                title: title(for: description), assignment: prompt)
            let execution = ExpectedTaskChildExecution(witness: witness, database: database, authorize: authorize)
            var captured = context
            captured.expectedTaskChild = execution
            NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
            guard execution.current() else {
                _ = execution.settle(failed: true)
                return nil
            }
            return (child, captured)
        } catch { return nil }
    }

    /// - Input: original owner and caller-bound worker context.
    /// - Output: true only for the original project root; standalone receives no project tools.
    /// - What: checked child A cannot execute reads in a foreign ordinary root B.
    /// - Dependencies: byte-exact stored scope and worktree coordinator's retained root.
    private static func expectedTaskWorkerRootMatches(owner: ExpectedTaskChildOwner, context: Context) -> Bool {
        let original = owner.scope.owner
        if original.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8) {
            return context.projectRoot.isEmpty && context.workingRoot == nil && context.allowedTools.isEmpty
        }
        guard context.projectRoot.utf8.elementsEqual(original.storedDirectory.utf8) else { return false }
        if let worktree = context.workingRoot { return worktree.hasPrefix("/") && worktree != "/" }
        return true
    }

    /// - Input: worker description, assignment and caller's retained context.
    /// - Output: an actual child outcome, or no child on checked creation failure.
    /// - What: unify expected-task dispatch/worktree/launch; unrelated existing callers retain their old path.
    /// - Dependencies: checked child owner and existing SubagentRunner.
    static func runExpectedTaskOrLegacy(description: String, prompt: String, context: Context)
        async -> (childID: String, text: String, failed: Bool) {
        if context.expectedTaskChildOwner != nil {
            guard let (child, owned) = await makeExpectedTaskChild(description: description, prompt: prompt, context: context)
            else { return ("", CapturedSubagentGuidance.unavailable, true) }
            let result = await runChild(child, description: description, prompt: prompt, context: owned)
            if !result.failed, let sink = owned.expectedTaskTerminalEvidenceSink {
                guard let execution = owned.expectedTaskChild,
                      await execution.deliverSuccessfulTerminalEvidence(to: sink)
                else { return (child.id, CapturedSubagentGuidance.unavailable, true) }
            }
            return (child.id, result.text, result.failed)
        }
        if let authorize = context.requestAuthorization {
            do { try await authorize() }
            catch { return ("", CapturedSubagentGuidance.unavailable, true) }
        }
        let child = makeChild(description: description, prompt: prompt, context: context)
        let result = await runChild(child, description: description, prompt: prompt, context: context)
        return (child.id, result.text, result.failed)
    }
}
