import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// CRUD `LocalProviderLogic` на изолированном хранилище исходных Data — чистые
/// функции, которые раньше покрывались только через живой UI/сеть.
@Suite("LocalProviderLogic — CRUD на изолированных JSON bytes")
struct LocalProviderLogicCRUDTests {

    private func defaults() -> RawSettingsDataAccess {
        OwnedCoreSettingsBytes.make()
    }

    private func config(id: String, enabled: Bool = true,
                        models: [String] = []) -> LocalProviderConfig {
        LocalProviderConfig(id: id, kind: .strata, isEnabled: enabled, models: models)
    }

    @Test("update: добавляет новую и заменяет существующую запись")
    func updateAddsAndReplaces() {
        let d = defaults()
        let a = config(id: "a")
        LocalProviderLogic.update(a, storage: d)
        #expect(LocalProviderLogic.load(storage: d).map(\.id) == ["a"])
        LocalProviderLogic.update(config(id: "b"), storage: d)
        #expect(Set(LocalProviderLogic.load(storage: d).map(\.id)) == ["a", "b"])
        var edited = a
        edited.models = ["llama3"]
        LocalProviderLogic.update(edited, storage: d)
        #expect(LocalProviderLogic.load(storage: d).first(where: { $0.id == "a" })?.models == ["llama3"])
    }

    @Test("remove: удаляет запись и возвращает остаток")
    func removeEntry() {
        let d = defaults()
        LocalProviderLogic.update(config(id: "a"), storage: d)
        LocalProviderLogic.update(config(id: "b"), storage: d)
        let remaining = LocalProviderLogic.remove(id: "a", storage: d)
        #expect(remaining.map(\.id) == ["b"])
    }

    @Test("setEnabled/isEnabled: переключение и отсутствующая запись")
    func enableToggle() {
        let d = defaults()
        LocalProviderLogic.update(config(id: "a", enabled: true), storage: d)
        LocalProviderLogic.setEnabled(id: "a", isEnabled: false, storage: d)
        #expect(LocalProviderLogic.isEnabled(id: "a", storage: d) == false)
        #expect(LocalProviderLogic.isEnabled(id: "missing", storage: d) == false)
        LocalProviderLogic.setEnabled(id: "missing", isEnabled: true, storage: d) // no-op
        #expect(LocalProviderLogic.load(storage: d).count == 1)
    }

    @Test("removeModel: удаляет модель; отсутствующий провайдер — no-op")
    func removeModelEntry() {
        let d = defaults()
        LocalProviderLogic.update(config(id: "a", models: ["m1", "m2"]), storage: d)
        LocalProviderLogic.removeModel("m1", from: "a", storage: d)
        #expect(LocalProviderLogic.load(storage: d).first?.models == ["m2"])
        LocalProviderLogic.removeModel("m2", from: "missing", storage: d) // no-op
        #expect(LocalProviderLogic.load(storage: d).first?.models == ["m2"])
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
