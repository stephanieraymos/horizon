import SwiftUI

/// Circular person avatar: loads the member's photo (egress-safe cache) or falls
/// back to initials. Photos come from `fam_family_members.avatar_url`.
struct PersonAvatar: View {
    let name: String
    let avatarURL: String?
    var size: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    private var s: CGFloat { size * min(scale, 1.4) }

    var body: some View {
        Group {
            if let s = avatarURL?.nilIfBlank, let url = URL(string: s) {
                CachedRemoteImage(url: url) { initials }
                    .scaledToFill()
            } else {
                initials
            }
        }
        .frame(width: s, height: s)
        .clipShape(Circle())
    }

    private var initials: some View {
        Circle().fill(Theme.Colors.brand.opacity(0.18))
            .overlay(
                Text(initialsText)
                    .font(.system(size: s * 0.4, weight: .semibold))
                    .foregroundStyle(Theme.Colors.brand)
            )
    }

    private var initialsText: String {
        let parts = name.split(separator: " ")
        let letters = parts.prefix(2).compactMap { $0.first }.map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}
