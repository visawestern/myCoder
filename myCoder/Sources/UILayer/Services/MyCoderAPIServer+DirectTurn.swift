import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// NotificationCenter delivers synchronously. A single panel or the fallback
/// service may accept this request, including during a view replacement.
@MainActor
final class APISendClaim {
    private var claimed = false
    private weak var owner: AppState?
    private(set) var outcome: ComposerSendAdmission?
    let createdChatID: String?
    let provenance: ComposerSendProvenance

    /// - Input: environment that resolved the request and its explicitly attributed origin.
    /// - Output: a fresh claim; internal producers default to automatic, not human.
    /// - What: prevent foreign consumption and never infer human origin from a notification claim alone.
    /// - Dependencies: AppState and the trusted HTTP request entry point.
    init(_ owner: AppState, provenance: ComposerSendProvenance = .hostAutomatic, createdChatID: String? = nil) {
        self.createdChatID = createdChatID
        self.owner = owner
        self.provenance = provenance
    }

    /// - Input: Candidate recipient's app state.
    /// - Output: True only for the first matching recipient.
    /// - What: Claims dispatch before any asynchronous work can start.
    /// - Dependencies: AppState.
    func take(_ state: AppState) -> Bool {
        guard state === owner, !claimed else { return false }
        claimed = true
        return true
    }

    /// - Input: the first matching panel and its actual synchronous send result.
    /// - Output: no value; the original API caller reads this immutable result.
    /// - What: taking a notification is not acceptance; only its receiver may complete once.
    /// - Dependencies: same AppState identity and single-consumer claim.
    func complete(_ result: ComposerSendAdmission, for state: AppState) {
        guard state === owner, claimed, outcome == nil else { return }
        outcome = result
    }
}

/// Optional per-request lower-level wire dependencies; cannot bypass route authorization.
package struct HeadlessAPIDirectIO {
    let session: URLSession
    let fallback: any DirectChatTransport
    let diagnostics: StreamDiagnostics.Sink
    package init(session: URLSession, fallback: any DirectChatTransport, diagnostics: StreamDiagnostics.Sink) {
        self.session = session
        self.fallback = fallback
        self.diagnostics = diagnostics
    }
}

extension MyCoderAPIServer {
    /// - Input: Already validated chat, API selection and optional isolated direct-wire dependencies.
    /// - Output: Accepted target and precise receipt when running without a view.
    /// - What: Offers the turn to the interactive panel first unless explicitly unattended.
    /// - Dependencies: SendRouteResolver, HeadlessDirectTurns, RotatingChatTransport.
    @MainActor
    static func deliver(_ resolved: ResolvedSendTarget, message: String, headless: Bool,
                        state: AppState, directIO: HeadlessAPIDirectIO? = nil,
                        createsChat: Bool = false) -> Result<ResolvedSendTarget, APISendRefusal> {
        var target = resolved
        let env = state.environment
        let chat = target.chatID
        guard !env.isBusyInAnotherWindow(chat), !env.headlessTurns.isRunning(chat) else { return .failure(.busy) }
        target.previousID = state.databaseBridge.loadMessageTail(sessionId: chat, take: 1).last?.id
        if !headless {
            let claim = APISendClaim(state, provenance: .apiHuman, createdChatID: createsChat ? chat : nil)
            NotificationCenter.default.post(name: .apiSendRequested, object: env,
                userInfo: ["message": message, "chatId": chat, "dispatchClaim": claim])
            if !claim.take(state) {
                switch claim.outcome {
                case .some(.accepted): return .success(target)
                case .some(.busy): return .failure(.busy)
                case .some(.refused), .none: return .failure(.saveFailed)
                }
            }
        }
        // A mounted recipient may queue while its own context preparation
        // holds the chat. Without that recipient, never start a second
        // unattended writer across the reserved pre-phase or draining window.
        guard !env.workspaceActivity.hasReservation(chat, for: env.turnPhases) else { return .failure(.busy) }
        let custom = state.customProviders
        let local = LocalProviderLogic.load(defaults: state.defaults)
        let route = SendRouteResolver.route(
            selectedProviderID: target.providerID, selectedModel: target.modelID,
            serverConnected: state.serverConnected, isACP: state.isSelectedACPProvider,
            customProviders: custom, localProviders: local, serverProviderIDs: state.serverProviders.map(\.id))
        guard let primary = CapturedDirectRoute(providerID: target.providerID, route: route).primary else {
            // Non-Direct notifications have their own consumer.
            return headless ? .failure(.unsupported) : .success(target)
        }
        guard !primary.model.isEmpty else { return .failure(.unsupported) }
        do { try DirectRequestDispatch.validate(primary, custom: custom, local: local) }
        catch { return .failure(.unsupported) }
        guard env.turnPhases.phase(for: chat)?.isActive != true else { return .failure(.busy) }
        let prompt = ModelParameterResolver.parameters(for: primary.model, defaults: state.defaults,
                                                       providers: custom).systemPrompt
        // This is an actual unattended text-only turn, not the selected chat's mounted scene or H05 route.
        let guidanceRoute = state.modelRoutingConfiguration.rotation.isEmpty && HeadlessTaskGuidance.supports(message)
            ? TaskGuidanceOwnerReceipt.RouteIdentity(route: route, providerID: target.providerID, modelID: primary.model)
            : nil
        let bridge = state.databaseBridge
        target.receipt = env.headlessTurns.startGuidanceAware(
            sessionID: chat, model: primary.model, message: message, systemPrompt: prompt,
            bridge: bridge, phases: env.turnPhases, guidanceRoute: guidanceRoute
        ) { turn, guidance in
            makeHeadlessTransport(primary: primary, custom: custom, bridge: bridge, state: state,
                                  directIO: directIO, turn: turn, guidance: guidance)
        }
        return target.receipt == nil ? .failure(.saveFailed) : .success(target)
    }

    /// - Input: the captured original direct route, store/settings owner and real reserved headless phase.
    /// - Output: the existing rotating direct transport, with optional isolated lower-level wire.
    /// - What: preserve every target admission and exact headless receipt on all actual physical POSTs.
    /// - Dependencies: DirectRequestDispatch, HeadlessTaskGuidance and retained request settings.
    @MainActor private static func makeHeadlessTransport(primary: RotationTarget, custom: [CustomProvider],
        bridge: DatabaseBridge, state: AppState, directIO: HeadlessAPIDirectIO?, turn: TurnPhaseCenter.Turn,
        guidance: HeadlessTaskGuidance.Prepared?) -> RotatingChatTransport {
        let env = state.environment
        let chat = turn.sessionID
        return RotatingChatTransport(
            targets: guidance == nil ? state.directRotationTargets(primary: primary) : [primary],
            currentTargets: { guidance == nil ? state.directRotationTargets(primary: primary) : [primary] },
            authorizeTarget: { candidate in
                guard env.turnPhases.isActive(turn) else { throw CancellationError() }
                let providers = state.customProviders
                let locals = LocalProviderLogic.load(defaults: state.defaults)
                try DirectRequestDispatch.validate(primary, custom: providers, local: locals)
                try DirectRequestDispatch.validate(candidate, custom: providers, local: locals)
                if let guidance {
                    guard ObjectIdentifier(state.databaseBridge) == ObjectIdentifier(bridge) else { throw DirectRouteInvalidated() }
                    try guidance.authorizeTarget(candidate, bridge: bridge, turn: turn, phases: env.turnPhases)
                }
            },
            onProviderHealth: { report in env.providerHealth.record(report) },
            session: directIO?.session,
            requestSettings: .init(defaults: state.defaults, providers: custom),
            diagnostics: directIO?.diagnostics ?? env.requestDiagnostics,
            consoleSessionID: chat, console: env.console,
            silenceMinutes: state.settings.streamSilenceMinutes,
            fallbackTransport: directIO?.fallback ?? URLSessionDirectChatTransport(),
            quotaGate: env.quotaGate, cooldowns: env.modelCooldowns)
    }

}
