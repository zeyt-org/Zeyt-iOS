import SwiftUI

extension Color {
    static let friendsBackground = Color(uiColor: .appBackground)
    static let friendsSurface = Color(uiColor: .pairxSurface)
    static let friendsMuted = Color(uiColor: .pairxMuted)
    static let friendsAccent = Color(uiColor: .pairxAccent)
    /// Main buttons with white text (UIColor.pairxAccentFill).
    static let friendsAccentFill = Color(uiColor: .pairxAccentFill)
    /// Words and icons on `friendsAccentFill` (UIColor.pairxOnAccentFill).
    static let friendsOnAccentFill = Color(uiColor: .pairxOnAccentFill)
    static let friendsText = Color(uiColor: .pairxText)
}
/// Glass belongs to controls; people and their state stay on calm surfaces in both themes.
private struct FriendsGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        if reduceTransparency { content.background(Color.friendsSurface, in: Capsule()) }
        else if #available(iOS 26.0, *) { content.glassEffect(.regular.interactive(), in: .capsule) }
        else { content.background(.ultraThinMaterial, in: Capsule()) }
    }
}
extension View {
    func friendsGlass() -> some View { modifier(FriendsGlass()) }
    func friendsCard() -> some View { padding(18).frame(maxWidth: .infinity, alignment: .leading).background(Color.friendsSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
}
struct FriendsAvatar: View {
    let name: String
    let image: UIImage?
    var size: CGFloat = 48
    /// The person's or chat's id: the colour of their row in the chat list (UIAvatarView's palette).
    var id: String? = nil
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else {
                // The chat list's look (UIAvatarView): initials «тон в тон», «ОП» not «Оп», in the person's palette colour.
                let tone = UIAvatarView.tone(forSeed: UIAvatarView.colorSeed(id: id, name: name))
                Text(UIAvatarView.initials(from: name))
                    .font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(Color(uiColor: tone.ink))
                    .frame(width: size, height: size)
                    .background(Color(uiColor: tone.fill))
            }
        }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
            // In a list the separator starts under the name beside the avatar (rows put 14 pt between them). Without this it followed the initials, whose width differs from row to row.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.trailing] + 14 }
    }
    /// A friend known by their Pairx account: the chat id of their dialog, so they wear their chat colour here too.
    @MainActor static func chatID(account: String) -> String? {
        ChatRuntime.shared.session?.store.conversations.first { !$0.isGroup && !$0.is_saved && $0.mobile_account_id == account }?.peer_id
    }
}
struct FriendsNameplate: View {
    let name, note: String
    var image: UIImage?
    /// The person's Pairx account, for their chat colour.
    var account: String? = nil
    var body: some View {
        HStack(spacing: 14) {
            FriendsAvatar(name: name, image: image, id: account.flatMap(FriendsAvatar.chatID(account:)))
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Color.friendsMuted) }
            }
            Spacer(minLength: 0)
        }
    }
}
struct FriendsErrorView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(Strings.Records.refreshFailed, systemImage: "wifi.exclamationmark").font(.headline)
            Text(message).font(.subheadline).foregroundStyle(Color.friendsMuted)
            Button(Strings.Common.retry, action: retry).frame(minHeight: 44)
        }.friendsCard()
    }
}

/// Switches in the monochrome language: the accent is the text colour, so a switch tinted with it
/// put the white knob on a near-white track on the dark theme. A switch takes the system green instead — a colour of
/// meaning («on»), as on Apple's own settings — and carries it to every switch below through the environment.
/// A menu cannot draw it and shows such a switch as grey dead rows: a `Toggle` in a `Menu` takes `.toggleStyle(.automatic)`.
struct PairxSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(SwitchToggleStyle()).tint(.green)
    }
}

extension View {
    /// The app's tint for a screen or sheet root: the accent, and green switches (PairxSwitchStyle).
    func pairxTint() -> some View { tint(.friendsAccent).toggleStyle(PairxSwitchStyle()) }
}
