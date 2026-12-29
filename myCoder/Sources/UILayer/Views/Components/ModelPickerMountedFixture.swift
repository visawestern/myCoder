import Foundation
import Observation
import SwiftUI
import MyCoderCore
import MyCoderServices

/// Native fixture data and observation only. Production always passes nil.
@MainActor @Observable
final class ModelPickerMountedFixture {
    static let coordinateSpace = "mycoder-native-picker-fixture"
    let appearance: PassiveRenderAppearance
    private(set) var providerID: String
    private(set) var selectedModel: String
    private(set) var models: [String]
    let control: @MainActor (ModelPickerFixtureControl, PrimitiveButtonStyleConfiguration) -> Void
    let query: @MainActor (String, String, Binding<String>) -> Void
    let frame: @MainActor (ModelPickerFixtureRegion, CGRect?) -> Void
    let empty: @MainActor (String) -> Void

    init(appearance: PassiveRenderAppearance, providerID: String, selectedModel: String, models: [String],
         control: @escaping @MainActor (ModelPickerFixtureControl, PrimitiveButtonStyleConfiguration) -> Void,
         query: @escaping @MainActor (String, String, Binding<String>) -> Void,
         frame: @escaping @MainActor (ModelPickerFixtureRegion, CGRect?) -> Void,
         empty: @escaping @MainActor (String) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.appearance = appearance
        self.providerID = providerID
        self.selectedModel = selectedModel
        self.models = models
        self.control = control
        self.query = query
        self.frame = frame
        self.empty = empty
    }

    /// - Input: synthetic provider, model and inventory.
    /// - Output: local observable presentation input.
    /// - What: changes no application state or settings.
    /// - Dependencies: fixture-only fields.
    func switchProvider(_ providerID: String, selectedModel: String, models: [String]) {
        self.providerID = providerID
        self.selectedModel = selectedModel
        self.models = models
    }

    /// - Input: an exact synthetic model ID.
    /// - Output: local selected model when it remains in the inventory.
    /// - What: executes only the local fixture's model choice.
    /// - Dependencies: fixture inventory.
    func select(_ modelID: String) {
        guard models.contains(where: { $0.utf8.elementsEqual(modelID.utf8) }) else { return }
        selectedModel = modelID
    }
}

enum ModelPickerFixtureControl: Hashable {
    case chip(UInt64), clear(UInt64), select(UInt64, String, String)
    var revision: UInt64 {
        switch self {
        case let .chip(revision), let .clear(revision), let .select(revision, _, _): revision
        }
    }
}

enum ModelPickerFixtureRegion: Hashable {
    case search(UInt64), viewport(UInt64), row(UInt64, String, String)
}

/// Production keeps precisely the original style; tests observe the real Button configuration.
@MainActor
struct ModelPickerFixtureButton: ViewModifier {
    let fixture: ModelPickerMountedFixture?
    let control: ModelPickerFixtureControl
    var plain = false

    /// - Input: the existing mounted control or region.
    /// - Output: the same view with fixture-only observation when supplied.
    /// - What: production uses the original path; testing adds no action or persistence.
    /// - Dependencies: fixture observation and SwiftUI.
    @ViewBuilder func body(content: Content) -> some View {
        if let fixture {
            content.buttonStyle(ModelPickerFixtureCaptureStyle(fixture: fixture, control: control)).id(control)
        } else if plain {
            content.buttonStyle(.plain)
        } else {
            content.buttonStyle(HandCursorButtonStyle())
        }
    }
}

@MainActor
private struct ModelPickerFixtureCaptureStyle: PrimitiveButtonStyle {
    let fixture: ModelPickerMountedFixture
    let control: ModelPickerFixtureControl

    /// - Input: the actual native button configuration.
    /// - Output: unchanged label and its test action receipt.
    /// - What: observes the local control without triggering it.
    /// - Dependencies: PrimitiveButtonStyle.Configuration.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { fixture.control(control, configuration) }
    }
}

/// Captures the binding of the actual mounted TextField, not a substitute search implementation.
@MainActor
struct ModelPickerFixtureQuery: ViewModifier {
    let fixture: ModelPickerMountedFixture?
    let providerID: String
    let label: String
    let binding: Binding<String>

    /// - Input: the existing mounted control or region.
    /// - Output: the same view with fixture-only observation when supplied.
    /// - What: production uses the original path; testing adds no action or persistence.
    /// - Dependencies: fixture observation and SwiftUI.
    @ViewBuilder func body(content: Content) -> some View {
        if let fixture {
            content.onAppear { fixture.query(providerID, label, binding) }
                .id(providerID)
                .onChange(of: providerID) { _, currentProvider in
                    fixture.query(currentProvider, label, binding)
                }
        } else {
            content
        }
    }
}

/// Background-only geometry in the inline fixture's coordinate system. Nothing is drawn or activated.
@MainActor
struct ModelPickerFixtureGeometry: ViewModifier {
    let fixture: ModelPickerMountedFixture?
    let region: ModelPickerFixtureRegion

    /// - Input: the existing mounted control or region.
    /// - Output: the same view with fixture-only observation when supplied.
    /// - What: production uses the original path; testing adds no action or persistence.
    /// - Dependencies: fixture observation and SwiftUI.
    @ViewBuilder func body(content: Content) -> some View {
        if let fixture {
            content.background {
                GeometryReader { proxy in
                    let bounds = proxy.frame(in: .named(ModelPickerMountedFixture.coordinateSpace))
                    Color.clear
                        .onAppear { fixture.frame(region, bounds) }
                        .onChange(of: bounds) { _, value in fixture.frame(region, value) }
                        .onDisappear { fixture.frame(region, nil) }
                }.id(region).allowsHitTesting(false)
            }
        } else {
            content
        }
    }
}

extension ModelPickerDropdown {
    /// - Input: a palette token and the original live color.
    /// - Output: explicit fixture color or the unchanged dynamic production color.
    /// - What: the live autoclosure is evaluated only outside the fixture.
    /// - Dependencies: PassiveRenderAppearance and ThemePalette.
    func ink(_ token: KeyPath<ThemePalette, ThemeRGB>, _ live: @autoclosure () -> Color) -> Color {
        fixture?.appearance.color(token) ?? live()
    }

    /// - Input: a localization key.
    /// - Output: the explicit fixture locale or the original live translation.
    /// - What: does not change language preferences.
    /// - Dependencies: PassiveRenderAppearance, L.t.
    func caption(_ key: AppLocalizationKey) -> String {
        fixture?.appearance.text(key) ?? L.t(key)
    }

    /// - Input: a localized count label and actual row count.
    /// - Output: a formatted count in the fixture or current live language.
    /// - What: does not read or change preferences in the fixture.
    /// - Dependencies: PassiveRenderAppearance, L.t.
    func caption(_ key: AppLocalizationKey, count: Int) -> String {
        guard let fixture else { return L.t(key, count) }
        return String(format: fixture.appearance.text(key), count)
    }
}
