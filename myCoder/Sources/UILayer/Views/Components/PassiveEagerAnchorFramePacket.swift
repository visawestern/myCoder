import AppKit
import SwiftUI
import MyCoderServices

/// Extra frame evidence only for a bounded eager feed. The normal navigator
/// preference is unchanged; duplicates remain visible for validation.
package struct PassiveEagerAnchorFramePacket: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        case row
        case contentExtent
    }

    package let stamp: PassiveEagerRevealAnchorController.Stamp
    package let kind: Kind
    package let rowID: String
    package let rect: CGRect

    package init(stamp: PassiveEagerRevealAnchorController.Stamp, rowID: String, rect: CGRect) {
        self.init(stamp: stamp, kind: .row, rowID: rowID, rect: rect)
    }

    private init(stamp: PassiveEagerRevealAnchorController.Stamp, kind: Kind,
                 rowID: String, rect: CGRect) {
        self.stamp = stamp
        self.kind = kind
        self.rowID = rowID
        self.rect = rect
    }

    /// - Input: exact layout stamp and content size. - Output: a typed extent packet.
    /// - What: keeps extent distinct from row IDs. - Dependencies: CGRect, CGSize.
    package static func contentExtent(stamp: PassiveEagerRevealAnchorController.Stamp,
                                     size: CGSize) -> Self {
        .init(stamp: stamp, kind: .contentExtent, rowID: "", rect: CGRect(origin: .zero, size: size))
    }
}

package struct PassiveEagerAnchorFrameKey: PreferenceKey {
    package static var defaultValue: [PassiveEagerAnchorFramePacket] { [] }
    /// - Input: accumulated packets and next preference value. - Output: merged packets in place.
    /// - What: retains duplicates for later rejection. - Dependencies: PreferenceKey.
    package static func reduce(value: inout [PassiveEagerAnchorFramePacket],
                               nextValue: () -> [PassiveEagerAnchorFramePacket]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// - Input: optional exact layout stamp. - Output: content with one passive extent preference.
    /// - What: emits the same-layout extent only in eligible eager mode for native calibration.
    /// - Dependencies: GeometryReader, PassiveEagerAnchorFrameKey.
    package func passiveEagerAnchorContentExtent(stamp: PassiveEagerRevealAnchorController.Stamp?) -> some View {
        background {
            if let stamp {
                GeometryReader { geo in
                    Color.clear.preference(key: PassiveEagerAnchorFrameKey.self,
                                           value: [.contentExtent(stamp: stamp, size: geo.size)])
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

