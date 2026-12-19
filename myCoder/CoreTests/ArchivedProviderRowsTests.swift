import Foundation
import Testing
@testable import MyCoderCore

@Suite("Retired provider configurations")
struct ArchivedProviderRowsTests {
    @Test func onlySupportedProvidersMayBeOffered() {
        #expect(!ProviderType.selectableTypes.contains(.ollama))
        #expect(!ProviderType.selectableTypes.contains(.openCodeZen))
        #expect(ProviderType.selectableTypes.contains(.openAI))
        #expect(LocalProviderKind.selectableKinds == [.strata])
    }

    @Test func damagedArchiveStillReservesItsIdentifierWithoutAnEndpoint() throws {
        let retired = try #require(CustomProvider.decodeList(Data(#"[{"id":"old","type":"OpenCode Zen","models":false}]"#.utf8))?.providers.first)
        #expect(retired.id == "old" && !retired.type.supportsDirectAPI && retired.baseURL.isEmpty)
        let defaults = try #require(UserDefaults(suiteName: "mycoder-retirement-\(UUID().uuidString)"))
        let original = Data(#"[17,{"id":"old","kind":"ollama","opaque":17}]"#.utf8)
        defaults.set(original, forKey: LocalProviderLogic.storageKey)
        defer { defaults.removeObject(forKey: LocalProviderLogic.storageKey) }
        let local = try #require(LocalProviderLogic.load(defaults: defaults).first)
        #expect(local.id == "old" && !local.kind.supportsDirectAPI && !local.isEnabled)
        #expect(defaults.data(forKey: LocalProviderLogic.storageKey) == original)
    }

    @Test(arguments: ["ollama", "openCode"])
    func activeEditsDoNotChangeArchivedRows(kind: String) throws {
        let defaults = try #require(UserDefaults(suiteName: "mycoder-retirement-\(UUID().uuidString)"))
        let source = Data("""
        [{"id":"old","kind":"\(kind)","name":"Archive","host":"localhost","port":123,"isEnabled":true,"models":["was here"],"futureField":{"v":71}}]
        """.utf8)
        defaults.set(source, forKey: LocalProviderLogic.storageKey)
        defer { defaults.removeObject(forKey: LocalProviderLogic.storageKey) }
        let archived = try #require(LocalProviderLogic.load(defaults: defaults).first)
        #expect(archived.models == ["was here"])
        #expect(defaults.data(forKey: LocalProviderLogic.storageKey) == source)
        #expect(LocalProviderLogic.providerOptions(from: [archived], includeDisabled: true).isEmpty)
        let live = LocalProviderConfig(id: "api", kind: .strata, models: ["supported"])
        LocalProviderLogic.save([live], defaults: defaults)
        let kept = try #require(defaults.data(forKey: LocalProviderLogic.storageKey))
        let rows = try #require(JSONSerialization.jsonObject(with: kept) as? [[String: Any]])
        let rawOld = try #require(rows.first { ($0["id"] as? String) == "old" })
        let original = try #require((JSONSerialization.jsonObject(with: source) as? [[String: Any]])?.first)
        #expect(NSDictionary(dictionary: rawOld).isEqual(to: original))
        #expect(LocalProviderLogic.providerOptions(from: LocalProviderLogic.load(defaults: defaults)).map(\.id) == ["api"])
    }
}
