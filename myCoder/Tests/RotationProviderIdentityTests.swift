import Testing
@testable import MyCoderServices
@testable import MyCoderUI

@Suite("1.8 · Провайдер начатого хода при смене выбора в чате")
struct RotationProviderIdentityTests {
    @Test("Одноимённая модель нового провайдера остаётся отдельным резервом")
    func selectionChange() throws {
        let blue = RotationTarget(providerID: "blue", baseURL: "blue-color", apiKey: nil, model: "same")
        let green = RotationTarget(providerID: "green", baseURL: "green-color", apiKey: nil, model: "same")
        let orange = RotationTarget(providerID: "orange", baseURL: "orange-color", apiKey: nil, model: "same")
        var selected = blue
        let captured = CapturedDirectRoute(
            providerID: selected.providerID,
            route: .openAICompatible(baseURL: selected.baseURL, apiKey: selected.apiKey, model: selected.model))

        // Окно переключили до первого запроса, затем поменяли порядок резервов.
        selected = green
        let primary = try #require(captured.primary)
        #expect(primary == blue)
        #expect(primary.key != selected.key)
        #expect(ModelRotationRunner.targets(primary: primary, rotation: [selected, orange, blue])
                == [blue, green, orange])
        #expect(ModelRotationRunner.targets(primary: primary, rotation: [orange, selected])
                == [blue, orange, green])
        #expect(ModelRotationRunner.targets(primary: primary, rotation: []) == [blue])
    }

    @Test("Писатель ролей использует провайдера назначения")
    func writerIdentity() throws {
        let kind = RoleTransportKind.openAICompatible(baseURL: "orange-color", apiKey: nil, model: "same")
        let target = try #require(RoutedToolTurnLogic.writerTarget(for: kind, providerID: "orange"))
        #expect(target.providerID == "orange")
        #expect(target.baseURL == "orange-color")
    }
}
