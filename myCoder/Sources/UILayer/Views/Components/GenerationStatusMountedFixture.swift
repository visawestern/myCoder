import SwiftUI
import MyCoderCore

/// The actual hidden native row's child regions and its own button receipt.
enum GenerationStatusFixtureRegion: Hashable, Sendable {
    case status(String)
    case retry
}

struct GenerationStatusFixtureKey: Hashable, Sendable {
    let visitID: UUID
    let region: GenerationStatusFixtureRegion
}

/// A complete snapshot of the real mounted child bounds. Removing an old
/// subtree must not send an imperative callback that clears a newer visit.
struct GenerationStatusFixtureFrames: PreferenceKey {
    static let defaultValue: [GenerationStatusFixtureKey: CGRect] = [:]

    /// - Input: Current mounted children and their local frame preferences.
    /// - Output: The aggregate snapshot keyed by the exact visit and region.
    /// - What: The native tree, not a reused onDisappear closure, determines membership.
    /// - Dependencies: SwiftUI PreferenceKey.
    static func reduce(value: inout [GenerationStatusFixtureKey: CGRect],
                       nextValue: () -> [GenerationStatusFixtureKey: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, current in current })
    }
}

/// Only a synthetic test may observe a mounted status row. This does not
/// execute a retry, read app settings, or receive operating-system input.
@MainActor
package struct GenerationStatusMountedFixture {
    static let coordinateSpace = "mycoder-native-retry-status"
    let visitID: UUID
    let control: @MainActor (UUID, PrimitiveButtonStyleConfiguration?) -> Void

    init(visitID: UUID, control: @escaping @MainActor (UUID, PrimitiveButtonStyleConfiguration?) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.visitID = visitID
        self.control = control
    }
}

/// Observe the actual child bounds in the fixture's chat-column coordinates.
/// The background consumes no layout space; production returns its content unchanged.
@MainActor
struct GenerationStatusFixtureGeometry: ViewModifier {
    let fixture: GenerationStatusMountedFixture?
    let region: GenerationStatusFixtureRegion

    /// - Input: Actual status text or button and optional synthetic observer.
    /// - Output: The original view with geometry observed only in a fixture.
    /// - What: Emit current child bounds; removed children contribute no value.
    /// - Dependencies: SwiftUI GeometryReader and PreferenceKey.
    @ViewBuilder func body(content: Content) -> some View {
        if let fixture {
            let key = GenerationStatusFixtureKey(visitID: fixture.visitID, region: region)
            content.background {
                GeometryReader { proxy in
                    let bounds = proxy.frame(in: .named(GenerationStatusMountedFixture.coordinateSpace))
                    Color.clear.preference(key: GenerationStatusFixtureFrames.self, value: [key: bounds])
                }
                .id(key)
                .allowsHitTesting(false)
            }
        } else {
            content
        }
    }
}

/// Only tests capture the real SwiftUI Button's configuration. Production
/// retains the existing hand-cursor style and never receives a fixture action.
@MainActor
struct GenerationStatusFixtureButton: ViewModifier {
    let fixture: GenerationStatusMountedFixture?

    /// - Input: Existing retry button and optional synthetic observer.
    /// - Output: The button with its usual style or a fixture-only receipt style.
    /// - What: The action is unchanged and never triggered by mounting.
    /// - Dependencies: SwiftUI PrimitiveButtonStyle.
    @ViewBuilder func body(content: Content) -> some View {
        if let fixture {
            content.buttonStyle(CaptureStyle(fixture: fixture)).id(fixture.visitID)
        } else {
            content.buttonStyle(HandCursorButtonStyle())
        }
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let fixture: GenerationStatusMountedFixture

        /// - Input: Actual mounted button configuration.
        /// - Output: Original button label and an observable local action receipt.
        /// - What: No automatic click; retire only this visit's receipt on disappearance.
        /// - Dependencies: SwiftUI PrimitiveButtonStyle.Configuration.
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .onAppear { fixture.control(fixture.visitID, configuration) }
                .onDisappear { fixture.control(fixture.visitID, nil) }
        }
    }
}
