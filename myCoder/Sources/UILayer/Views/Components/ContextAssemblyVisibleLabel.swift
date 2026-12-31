import SwiftUI
import Foundation

/// Each visible assembly Text has one stable layout slot. The optional
/// debug witness samples that very Text's caption and actual allocated size;
/// it neither creates another label nor changes the production text.
enum ContextAssemblyLabelSlot: Hashable, Sendable {
    case currentStage
    case entryTitle(UUID)
    case entryRequest(UUID)
    case entryProcessing(UUID)
    case entryResult(UUID)
}

#if DEBUG
struct ContextAssemblyLabelRenderProbe: Sendable {
    let observe: @MainActor @Sendable (ContextAssemblyLabelSlot, String, CGSize) -> Void
}

extension EnvironmentValues {
    @Entry var contextAssemblyLabelRenderProbe: ContextAssemblyLabelRenderProbe? = nil
}

private struct ContextAssemblyLabelGeometry: Equatable, Sendable {
    let caption: String
    let size: CGSize
}
#endif

struct ContextAssemblyVisibleLabel: View {
    let caption: String
    let slot: ContextAssemblyLabelSlot
    #if DEBUG
    @Environment(\.contextAssemblyLabelRenderProbe) private var probe
    #endif

    var body: some View {
        let text = caption
        #if DEBUG
        // Capture values before the Sendable geometry transform; do not
        // capture the actor-isolated view's dynamic environment.
        let observationSlot = slot
        if let probe {
            Text(verbatim: text)
                .onGeometryChange(for: ContextAssemblyLabelGeometry.self) { geometry in
                    .init(caption: text, size: geometry.size)
                } action: { sample in
                    guard sample.size.width > 0, sample.size.height > 0 else { return }
                    probe.observe(observationSlot, sample.caption, sample.size)
                }
        } else {
            Text(verbatim: text)
        }
        #else
        Text(verbatim: text)
        #endif
    }
}
