import Foundation
import MyCoderCore
import MyCoderServices

extension ChatPanelView {
    /// - Input: current AppState at completed-review capture.
    /// - Output: ordered immutable internal direct routes using that exact settings domain.
    /// - What: legacy global resolvers cannot read another app profile's credentials or endpoints.
    /// - Dependencies: role/provider catalog and existing internal model Store.
    @MainActor func captureOwnedInternalReviewRoutes() -> OwnedInternalReviewRoutes? {
        let state = appState
        return .init(refs: state.environment.internalModels.models, custom: state.customProviders,
                     local: LocalProviderLogic.load(defaults: state.defaults),
                     defaults: state.defaults, home: state.registryHomeDirectory)
    }

    /// - Input: original review route binding.
    /// - Output: true only while the original ordered route owner remains current.
    /// - What: caller's sticky lifetime additionally validates terminal, phase, session and DB owner.
    /// - Dependencies: exact retained routes and current AppState settings.
    @MainActor func ownedInternalReviewRoutesCurrent(_ binding: OwnedInternalReviewRoutes?) -> Bool {
        let state = appState
        return binding?.matches(refs: state.environment.internalModels.models, custom: state.customProviders,
            local: LocalProviderLogic.load(defaults: state.defaults), defaults: state.defaults,
            home: state.registryHomeDirectory) == true
    }

    /// - Input: exact captured reviewer, ordered model Store and existing retry count.
    /// - Output: direct text-only completion, or cancellation before/after a retired request.
    /// - What: use the actual runner's retry semantics, its own exact route, and final physical gate.
    /// - Dependencies: retained route and existing sticky review lifetime.
    @MainActor func completeOwnedInternalReview(_ messages: [DirectChatMessage], store: InternalModelStore,
        lifetime: LegacyQualityReviewLifetime, rounds: Int) async throws -> String {
        guard lifetime.check(), let routes = lifetime.internalRoutes else { throw CancellationError() }
        let result = try await InternalModelRunner.complete(messages: messages, store: store, rounds: rounds,
            completer: { request in try await routes.complete(request, authorizeDispatch: {
                guard lifetime.check() else { throw CancellationError() }
            }) }, routeResolver: { routes.route(for: $0) },
            admitDispatch: { @MainActor in lifetime.check() })
        guard lifetime.check() else { throw CancellationError() }
        return result
    }
}
