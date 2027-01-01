import SwiftUI
import MyCoderCore
import MyCoderServices

/// Geometry of the actual rendered screenshot timeline segment. The
/// optional witness is not a substitute renderer or a display-data source.
package enum BrowserScreenshotRenderedKind: Equatable {
    case tools([Data])
    case image(String)
    case other

    package init(segment: MessageContentSegment) {
        switch segment {
        case .toolCalls(let steps): self = .tools(steps.map { Data(($0.callID ?? "").utf8) })
        case .part(.image(let payload, _)): self = .image(payload)
        default: self = .other
        }
    }
}

package struct BrowserScreenshotRenderedReceipt: Equatable {
    package let index: Int
    package let kind: BrowserScreenshotRenderedKind
    package let frame: CGRect
}

package struct BrowserScreenshotLayoutWitness {
    let coordinateSpace: UUID
    let record: @MainActor (BrowserScreenshotRenderedReceipt) -> Void

    package init(coordinateSpace: UUID, record: @escaping @MainActor (BrowserScreenshotRenderedReceipt) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.coordinateSpace = coordinateSpace
        self.record = record
    }
}

private struct BrowserScreenshotLayoutWitnessKey: EnvironmentKey {
    static let defaultValue: BrowserScreenshotLayoutWitness? = nil
}

extension EnvironmentValues {
    package var browserScreenshotLayoutWitness: BrowserScreenshotLayoutWitness? {
        get { self[BrowserScreenshotLayoutWitnessKey.self] }
        set { self[BrowserScreenshotLayoutWitnessKey.self] = newValue }
    }
}

@MainActor
struct BrowserScreenshotSegmentLayout: ViewModifier {
    let index: Int
    let segment: MessageContentSegment
    @Environment(\.browserScreenshotLayoutWitness) private var witness

    /// - Input: genuine timeline segment view.
    /// - Output: unchanged view, plus layout receipt only for an explicitly supplied fixture.
    /// - What: record the actual rendered frame and exact call or image identity.
    /// - Dependencies: GeometryReader, BrowserScreenshotLayoutWitness.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let witness {
            content.background {
                GeometryReader { proxy in
                    let receipt = BrowserScreenshotRenderedReceipt(index: index,
                        kind: .init(segment: segment), frame: proxy.frame(in: .named(witness.coordinateSpace)))
                    Color.clear
                        .onAppear { witness.record(receipt) }
                        .onChange(of: receipt) { _, current in witness.record(current) }
                }
            }
        } else {
            content
        }
    }
}
