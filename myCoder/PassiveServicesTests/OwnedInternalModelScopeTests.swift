import Foundation
import Testing
import MyCoderServices

@MainActor
@Suite("Explicit standalone internal-model scope")
struct OwnedInternalModelScopeTests {
    @Test("Shared model owners preserve ordered mutations and route revision; independent scope remains isolated")
    func inMemoryOwnershipAndMutation() {
        let first = InternalModelRef(providerID: "synthetic", modelID: "first")
        let second = InternalModelRef(providerID: "synthetic", modelID: "second")
        let store = InternalModelStore(inMemory: [first])
        let shared = AppProviderAccountScope(internalModels: store)
        let independent = AppProviderAccountScope(internalModels: InternalModelStore(inMemory: [second]))
        #expect(shared.internalModels === store)
        #expect(independent.internalModels !== store)
        let initialRevision = store.authorityRevision
        store.add(first)
        #expect(store.authorityRevision == initialRevision)
        shared.internalModels.add(second)
        #expect(store.models == [first, second])
        #expect(store.authorityRevision != initialRevision)
        let addedRevision = store.authorityRevision
        store.move(second, offset: -1)
        #expect(shared.internalModels.models == [second, first])
        #expect(store.authorityRevision != addedRevision)
        let movedRevision = store.authorityRevision
        shared.internalModels.remove(first)
        #expect(store.models == [second])
        #expect(store.authorityRevision != movedRevision)
        let removedRevision = store.authorityRevision
        store.replaceAll([first])
        #expect(store.models == [first])
        #expect(store.authorityRevision != removedRevision)
        #expect(independent.internalModels.models == [second])
    }
}
