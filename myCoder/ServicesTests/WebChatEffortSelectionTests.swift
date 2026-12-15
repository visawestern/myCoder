import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Effort injection must never inherit an unverified capability from another
/// model: before any live profile the legacy persisted value is kept, after
/// discovery only the selected model's own efforts are allowed.
@Suite("WebChatEffortSelection — pure capability gate")
struct WebChatEffortSelectionTests {

    @Test("no discovered models keeps the legacy persisted effort")
    func legacyEffort() {
        #expect(WebChatEffortSelection.resolve(
            configured: .high, discoveredModels: [], selectedModelName: "k2") == .high)
    }

    @Test("discovered but undetected model has no verified effort")
    func undetectedModel() {
        let models = [WebProviderModel(name: "k2", availableEfforts: [.medium])]
        #expect(WebChatEffortSelection.resolve(
            configured: .high, discoveredModels: models, selectedModelName: "missing") == nil)
    }

    @Test("catalog dropdown selectors are trimmed and empty entries dropped")
    func dropdownSelectors() {
        #expect(WebChatEffortSelection.dropdownSelectors(from: nil).isEmpty)
        #expect(WebChatEffortSelection.dropdownSelectors(from: " , ") == [])
        #expect(WebChatEffortSelection.dropdownSelectors(
            from: " div.a , [role='button'] ,") == ["div.a", "[role='button']"])
    }

    @Test("selected model keeps only its own supported effort")
    func supportedAndUnsupportedEfforts() {
        let models = [WebProviderModel(name: "k2", availableEfforts: [.medium, .high])]
        #expect(WebChatEffortSelection.resolve(
            configured: .high, discoveredModels: models, selectedModelName: "k2") == .high)
        #expect(WebChatEffortSelection.resolve(
            configured: .low, discoveredModels: models, selectedModelName: "k2") == nil)
    }
}
