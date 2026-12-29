import SwiftUI

/// What my profile and a person's page share, drawn as the contact card of iOS 26 is: the
/// page lit by the person's colour from the top, round glass actions under the name, the description when there is one and
/// the day they joined as a quiet line at the end. The @username stays under the name and is not repeated here.

/// The person's colour behind the top of the page, fading into the page's own background before the content: the contact
/// card's poster, kept calm so the groups below stay on the app's surfaces. Behind the photo and the name only.
struct ProfileBackdrop: View {
    /// The colour seed: `UIAvatarView.colorSeed`, which also follows the colour the person chose (AvatarColors).
    let seed: Int
    let dark: Bool
    @ObservedObject private var colors = AvatarColors.shared
    var body: some View {
        let pair = UIAvatarView.paletteGradient(forSeed: seed)
        let top = Color(uiColor: pair.top).opacity(dark ? 0.62 : 0.5)
        LinearGradient(stops: [
            .init(color: top, location: 0),
            .init(color: Color(uiColor: pair.bottom).opacity(dark ? 0.3 : 0.22), location: 0.5),
            .init(color: Color(uiColor: pair.bottom).opacity(0), location: 1),
        ], startPoint: .top, endPoint: .bottom)
        // The top colour goes on above, so a pull past the top shows more of it and not the page's own background
        // (a white band opened over the photo).
        .overlay(alignment: .top) { top.frame(height: 3000).offset(y: -3000) }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// My own backdrop: my id comes with the chat session, which may start after the profile is drawn, and until then the
/// colour would be counted from the name alone and differ from the photo's.
struct OwnProfileBackdrop: View {
    let name: String
    let dark: Bool
    @ObservedObject private var me = OwnChatID.shared
    var body: some View {
        ProfileBackdrop(seed: UIAvatarView.colorSeed(id: me.id, name: name), dark: dark)
    }
}

extension View {
    /// The backdrop under a profile's top block, reaching the screen's top edge (under the bar and a pull's bounce) and the
    /// side edges past the page's margins.
    func profileBackdrop<Backdrop: View>(margin: CGFloat, @ViewBuilder _ backdrop: () -> Backdrop) -> some View {
        background(alignment: .top) {
            backdrop().frame(height: 640).padding(.horizontal, -margin).offset(y: -300)
        }
    }
}

/// One action of the row under the name, as the contact card has them: a round button of the system's glass with its word
/// under it, all of the row equally wide.
struct ProfileCircleAction<Icon: View>: View {
    let title: String
    var badge = 0
    let run: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button { ScreenFront.tap(run) } label: { ProfileCircleLabel(title: title, badge: badge, icon: icon) }.buttonStyle(ProfileCirclePress())
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
            .accessibilityLabel(badge > 0 ? Strings.Settings.tileRequests(title, badge) : title)
    }
}

/// The same round action opening a menu (a community's «Уведомления»).
struct ProfileCircleMenu<Icon: View, Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let icon: () -> Icon
    var body: some View {
        // The menu lies clear over the drawing: on iOS 27 glass inside a menu's label with words under it is drawn over the
        // whole label, larger than the row's other circles and on top of the word.
        // Toggles are the menu's own check marks: under the screen's switches (pairxTint) they came grey and could not be tapped.
        ProfileCircleLabel(title: title, badge: 0, icon: icon).accessibilityHidden(true)
            .overlay { Menu { content().toggleStyle(.automatic) } label: { Color.clear.contentShape(Rectangle()) }.accessibilityLabel(title) }
    }
}

/// The circle of glass with its icon and the word under it.
struct ProfileCircleLabel<Icon: View>: View {
    let title: String
    let badge: Int
    @ViewBuilder let icon: () -> Icon
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        VStack(spacing: 6) {
            icon().foregroundStyle(Color(uiColor: .pairxText)).frame(width: 58, height: 58)
                .modifier(ProfileCircleGlass())
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)").font(.caption2.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20).background(.red, in: Capsule())
                            .offset(x: 4, y: -2).accessibilityHidden(true)
                    }
                }
            Text(title).font(.caption.weight(.medium)).foregroundStyle(Color(uiColor: .pairxText))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.75).multilineTextAlignment(.center)
        }.frame(width: 86).opacity(enabled ? 1 : 0.5).contentShape(Rectangle())
    }
}

/// The system's Liquid Glass on iOS 26; a material circle before it.
private struct ProfileCircleGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.glassEffect(.regular.interactive(), in: Circle()) }
        else { content.background(.regularMaterial, in: Circle()) }
    }
}

/// The glass answers the finger by itself on iOS 26; before it the circle dims, as the system's buttons do.
private struct ProfileCirclePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *) { configuration.label }
        else { configuration.label.opacity(configuration.isPressed ? 0.6 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed) }
    }
}

/// The row of actions, centred and as wide as its buttons, as the contact card's: two of them stay side by side.
struct ProfileActionRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(alignment: .top, spacing: 4, content: content).frame(maxWidth: .infinity)
    }
}

/// The description (`account/profile`) on its own card, only when there is one. A failed
/// read says so with «Повторить».
struct ProfileInfoCard: View {
    let details: ProfileDetails?
    let failed: Bool
    /// What the chat server knows about them, shown until `details` has a description of its own.
    var bio = ""
    let retry: () -> Void

    private var about: String {
        guard let details, !details.description.isEmpty else { return bio }
        return details.description
    }

    var body: some View {
        if !about.isEmpty || (details == nil && failed) {
            ProfileGroup {
                if !about.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Strings.Profile.bio).font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted))
                        Text(about).font(.body).foregroundStyle(Color(uiColor: .pairxText))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                }
                if details == nil && failed {
                    if !about.isEmpty { ProfileDivider(inset: 16) }
                    ProfileCell {
                        Text(Strings.Profile.detailsFailed).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                        Spacer(minLength: 8)
                        Button(Strings.Common.retry, action: retry).font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxAccent))
                    }
                }
            }
        }
    }
}

/// «В Zeyt с 6 дек. 2026 г.»: a quiet line at the end of the page, not a card of its own.
struct ProfileJoinedNote: View {
    let details: ProfileDetails?
    var body: some View {
        if let details {
            Text(Strings.Profile.memberSince + " " + details.registrationDate())
                .font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }
}
