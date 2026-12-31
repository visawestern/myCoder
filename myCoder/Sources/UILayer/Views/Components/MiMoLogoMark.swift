import SwiftUI
import AppKit
import MyCoderCore
import MyCoderStorage

/// The myCoder mark shown above the new task composer.
package struct MiMoLogoMark: View {
    package var size: CGFloat = 140

    package var body: some View {
        Image(nsImage: MiMoLogoLoader.image ?? NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .antialiased(true)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel(L.t(.appDisplayName))
    }
}

package enum MiMoLogoLoader {
    package static let resourceName = "myCoderMark"

    /// - What: Resolve packaged resources without relying on the SwiftPM build directory.
    /// - Input: Application bundle, including a relocated .app.
    /// - Output: The storage resource bundle, or the app for a direct asset fallback.
    /// - Dependencies: Foundation bundle layout and SwiftPM storage resources.
    package static func resolveBundle(in app: Bundle) -> Bundle {
        guard app.bundleURL.pathExtension == "app" else {
            return AgentResourceCatalog.catalogBundle
        }
        guard let url = app.url(forResource: "myCoder_MyCoderStorage", withExtension: "bundle"),
              let resources = Bundle(url: url) else { return app }
        return resources
    }

    package static var resourceBundle: Bundle { resolveBundle(in: .main) }

    @MainActor package static let image: NSImage? = {
        let bundle = resourceBundle
        for ext in ["png", "svg"] {
            if let url = bundle.url(forResource: resourceName, withExtension: ext),
               let image = NSImage(contentsOf: url), image.isValid { return image }
        }
        return nil
    }()
}

extension MyCoderLogoSpec {
    /// SwiftUI accent color for the myCoder mark; kept in the UI layer so the
    /// Models layer stays free of SwiftUI.
    package static var accentColor: Color {
        Color(red: 0.431, green: 0.906, blue: 0.949)
    }
}
