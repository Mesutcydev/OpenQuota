import SwiftUI

/// The provider's own logo in a single colour, or an SF Symbol for the few
/// without one (LiteLLM, custom endpoints). Compiled into the app and the
/// widget extension, so a provider looks the same in both.
///
/// Logos are named by provider id in `Logos.xcassets`; see THIRD_PARTY.md.
struct ProviderMark: View {
    let providerID: String?
    let symbol: String?
    var size: CGFloat

    var body: some View {
        Group {
            if let image {
                image.resizable().scaledToFit()
            } else {
                Image(systemName: symbol ?? "gauge").font(.system(size: size * 0.86, weight: .semibold))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var image: Image? { Self.logo(providerID) }

    static func logo(_ providerID: String?) -> Image? {
        guard let providerID, UIImage(named: "logo/\(providerID)") != nil else { return nil }
        return Image(decorative: "logo/\(providerID)")
    }
}
