import Testing
@testable import MyCoderCore

@Suite("Composer model controls")
struct ComposerToolbarModelControlsTests {
    struct SingleModelCase: Sendable {
        let parameters: Bool
        let variants: Bool
        let ordered: [ComposerToolbarModelControls.Control]
        let secondaryCount: Int
    }

    private static let singleModelCases: [SingleModelCase] = [
        .init(parameters: false, variants: false,
              ordered: [.routing, .provider, .model], secondaryCount: 2),
        .init(parameters: true, variants: false,
              ordered: [.routing, .provider, .model, .parameters, .forceAllTools], secondaryCount: 2),
        .init(parameters: false, variants: true,
              ordered: [.routing, .provider, .model, .variant], secondaryCount: 3),
        .init(parameters: true, variants: true,
              ordered: [.routing, .provider, .model, .parameters, .forceAllTools, .variant], secondaryCount: 3),
    ]

    @Test("Single-model controls keep routing first, then eligible selectors in order",
          arguments: singleModelCases)
    func singleModel(fixture: SingleModelCase) {
        let controls = ComposerToolbarModelControls(
            mode: .single, hasModelParameters: fixture.parameters, hasVariants: fixture.variants
        )
        #expect(controls.ordered == fixture.ordered)
        #expect(controls.secondarySelectorCount == fixture.secondaryCount)
        #expect(controls.hasParameters == fixture.parameters)
        #expect(!controls.routingUsesModelWidth)
    }

    @Test("Per-role routing replaces the single-model controls and reuses the model width",
          arguments: [false, true], [false, true])
    func perRole(hasParameters: Bool, hasVariants: Bool) {
        let controls = ComposerToolbarModelControls(
            mode: .perRole, hasModelParameters: hasParameters, hasVariants: hasVariants
        )
        #expect(controls.ordered == [.routing])
        #expect(controls.secondarySelectorCount == 1)
        #expect(!controls.hasParameters)
        #expect(controls.routingUsesModelWidth)
    }
}
