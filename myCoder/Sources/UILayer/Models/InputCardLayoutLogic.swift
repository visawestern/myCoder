import CoreGraphics
import SwiftUI

/// Layout + motion for the empty-state sci-fi input capsule.
package enum InputCardLayoutLogic {
    package static let contentHorizontalPadding: CGFloat = 14
    package static let capsuleCornerRadius: CGFloat = 22
    package static let headerExpansionTravel: CGFloat = 42
    package static let footerExpansionTravel: CGFloat = 46
    package static let sectionSpacing: CGFloat = 0

    package static var expansionAnimation: Animation {
        .spring(response: 0.52, dampingFraction: 0.84)
    }

    package static func headerExpansionOffset(progress: CGFloat, travel: CGFloat = headerExpansionTravel) -> CGFloat {
        (1 - clamped(progress)) * travel
    }

    package static func footerExpansionOffset(progress: CGFloat, travel: CGFloat = footerExpansionTravel) -> CGFloat {
        -((1 - clamped(progress)) * travel)
    }

    package static func sectionOpacity(progress: CGFloat) -> Double {
        Double(clamped(progress))
    }

    private static func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}
