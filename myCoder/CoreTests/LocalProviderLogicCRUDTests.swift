import Testing
import Foundation
@testable import MyCoderCore

/// CRUD `LocalProviderLogic` на изолированном домене UserDefaults — чистые
/// функции, которые раньше покрывались только через живой UI/сеть.
@Suite("LocalProviderLogic — CRUD на изолированных defaults")
struct LocalProviderLogicCRUDTests {

    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "local-providers-\(UUID().uuidString)")!
    }

    private func config(id: String, enabled: Bool = true,
                        models: [String] = []) -> LocalProviderConfig {
        LocalProviderConfig(id: id, kind: .ollama, isEnabled: enabled, models: models)
    }

    @Test("update: добавляет новую и заменяет существующую запись")
    func updateAddsAndReplaces() {
        let d = defaults()
        let a = config(id: "a")
        LocalProviderLogic.update(a, defaults: d)
        #expect(LocalProviderLogic.load(defaults: d).map(\.id) == ["a"])
        LocalProviderLogic.update(config(id: "b"), defaults: d)
        #expect(Set(LocalProviderLogic.load(defaults: d).map(\.id)) == ["a", "b"])
        var edited = a
        edited.models = ["llama3"]
        LocalProviderLogic.update(edited, defaults: d)
        #expect(LocalProviderLogic.load(defaults: d).first(where: { $0.id == "a" })?.models == ["llama3"])
    }

    @Test("remove: удаляет запись и возвращает остаток")
    func removeEntry() {
        let d = defaults()
        LocalProviderLogic.update(config(id: "a"), defaults: d)
        LocalProviderLogic.update(config(id: "b"), defaults: d)
        let remaining = LocalProviderLogic.remove(id: "a", defaults: d)
        #expect(remaining.map(\.id) == ["b"])
    }

    @Test("setEnabled/isEnabled: переключение и отсутствующая запись")
    func enableToggle() {
        let d = defaults()
        LocalProviderLogic.update(config(id: "a", enabled: true), defaults: d)
        LocalProviderLogic.setEnabled(id: "a", isEnabled: false, defaults: d)
        #expect(LocalProviderLogic.isEnabled(id: "a", defaults: d) == false)
        #expect(LocalProviderLogic.isEnabled(id: "missing", defaults: d) == false)
        LocalProviderLogic.setEnabled(id: "missing", isEnabled: true, defaults: d) // no-op
        #expect(LocalProviderLogic.load(defaults: d).count == 1)
    }

    @Test("removeModel: удаляет модель; отсутствующий провайдер — no-op")
    func removeModelEntry() {
        let d = defaults()
        LocalProviderLogic.update(config(id: "a", models: ["m1", "m2"]), defaults: d)
        LocalProviderLogic.removeModel("m1", from: "a", defaults: d)
        #expect(LocalProviderLogic.load(defaults: d).first?.models == ["m2"])
        LocalProviderLogic.removeModel("m2", from: "missing", defaults: d) // no-op
        #expect(LocalProviderLogic.load(defaults: d).first?.models == ["m2"])
    }

    @Test("providerOptions: фильтрация по isEnabled и includeDisabled")
    func providerOptionsFilter() {
        let options = LocalProviderLogic.providerOptions(from: [
            config(id: "on", enabled: true), config(id: "off", enabled: false)
        ])
        #expect(options.map(\.id) == ["on"])
        let all = LocalProviderLogic.providerOptions(from: [
            config(id: "on", enabled: true), config(id: "off", enabled: false)
        ], includeDisabled: true)
        #expect(Set(all.map(\.id)) == ["on", "off"])
    }
}
