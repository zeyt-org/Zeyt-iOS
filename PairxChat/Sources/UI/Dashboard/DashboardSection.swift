#if canImport(ExpoModulesCore)
import ExpoModulesCore
#endif
import SwiftUI

struct DashboardSnapshot: Decodable {
    let account, name, theme, version, error: String
    var section, notice: String
    let dark, active, preview, haptics, busy: Bool
}
@MainActor final class DashboardPresentation: ObservableObject {
    @Published var snapshot: DashboardSnapshot
    var send: (String, Any?) -> Void = { _, _ in }
    var height: (CGFloat) -> Void = { _ in }
    init(_ snapshot: DashboardSnapshot) { self.snapshot = snapshot }
    func action(_ name: String, _ value: Any? = nil) {
        guard snapshot.active else { return }
        send(name, value)
    }
}
private struct DashboardHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct DashboardGlass: ViewModifier {
    let circle: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.buttonStyle(.glass).buttonBorderShape(circle ? .circle : .capsule) }
        else { content.buttonStyle(.bordered).buttonBorderShape(.capsule) }
    }
}
extension View {
    func dashboardCard() -> some View {
        padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 24))
    }
    func dashboardGlass(circle: Bool = false) -> some View { modifier(DashboardGlass(circle: circle)).menuStyle(.button).tint(Color(uiColor: .pairxText)) }
    func dashboardNote() -> some View { font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted)) }
}
/// A titled block of settings rows on one calm surface, as in the system Settings and in messengers.
struct ProfileGroup<Content: View>: View {
    let title, footer: String
    @ViewBuilder let content: () -> Content
    init(_ title: String = "", footer: String = "", @ViewBuilder content: @escaping () -> Content) { self.title = title; self.footer = footer; self.content = content }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty {
                // The system list's own header: on iOS 26 a title-case headline, as «Новый чат», polls and the group's
                // editor draw it; before it the capitals of the grouped lists.
                Group {
                    if #available(iOS 26.0, *) { Text(title).font(.headline) }
                    else { Text(title.uppercased()).font(.footnote.weight(.semibold)) }
                }.foregroundStyle(Color(uiColor: .pairxMuted)).padding(.leading, 16).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0, content: content).background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            if !footer.isEmpty { Text(footer).font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted)).padding(.horizontal, 16) }
        }
    }
}
struct ProfileDivider: View {
    /// 60 pt clears a row's icon; rows without one use 16.
    var inset: CGFloat = 60
    var body: some View { Divider().padding(.leading, inset) }
}
/// A row of a group for anything but navigation: a switch, a picker, a value.
struct ProfileCell<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: 12, content: content).padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52)
    }
}
struct ProfileRow: View {
    let icon: String
    let tint: Color
    let title: String
    var value = ""
    var chevron = true
    var destructive = false
    var selected = false
    /// A count waiting behind the row: red, before the chevron. The caller says what it
    /// counts to VoiceOver.
    var badge = 0
    /// The icon alone in the accent colour, without the tinted square: the profile's own look.
    var plain = false
    /// A title longer than the row goes on to the next line instead of being cut.
    var wraps = false
    /// Opening something, it waits for a sheet still sliding away: asked for sooner, the page or the sheet never came.
    let action: () -> Void
    /// Each press of the row: its icon plays once (profileIconEffect).
    @State private var presses = 0
    var body: some View {
        Button { ScreenFront.tap(action) } label: {
            HStack(spacing: 14) {
                PairxGlyph.image(icon, size: plain ? 19 : 15, weight: plain ? .regular : .semibold).foregroundStyle(plain ? tint : .white)
                    .profileIconEffect(icon, value: presses)
                    .frame(width: 30, height: 30).background(plain ? .clear : tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityHidden(true)
                Text(title).font(.body).lineLimit(wraps ? nil : 1).multilineTextAlignment(.leading).layoutPriority(1).foregroundStyle(destructive ? Color.red : Color(uiColor: .pairxText))
                Spacer(minLength: 8)
                if !value.isEmpty { Text(value).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted)).lineLimit(1) }
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(minWidth: 24, minHeight: 24).background(.red, in: Capsule()).accessibilityHidden(true)
                }
                if selected { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxAccent)) }
                if chevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxMuted).opacity(0.6)) }
            }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
        }.buttonStyle(ProfileRowPress { presses += 1 }).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A plain row that tells when the finger comes down on it, so the icon plays then, not after the page has gone.
private struct ProfileRowPress: ButtonStyle {
    let pressed: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        // Dims under the finger as the plain style did.
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
            .onChange(of: configuration.isPressed) { down in if down { pressed() } }
    }
}

extension View {
    /// A settings icon comes alive once on `value`'s change, each in its own way: a bell or a raised hand wiggles, a
    /// gear or the theme's half circle turns, the rest bounce (iOS 17 bounce, iOS 18 wiggle and rotate).
    @ViewBuilder func profileIconEffect<V: Equatable>(_ icon: String, value: V) -> some View {
        if #available(iOS 18.0, *) {
            if icon.hasPrefix("bell") || icon.hasPrefix("hand") || icon.hasPrefix("questionmark") {
                symbolEffect(.wiggle.byLayer, options: .nonRepeating, value: value)
            } else if icon.hasPrefix("gear") || icon.hasPrefix("circle.lefthalf") || icon.hasPrefix("arrow.triangle") {
                symbolEffect(.rotate.byLayer, options: .nonRepeating, value: value)
            } else {
                symbolEffect(.bounce.byLayer, options: .nonRepeating, value: value)
            }
        } else if #available(iOS 17.0, *) {
            symbolEffect(.bounce, options: .nonRepeating, value: value)
        } else {
            self
        }
    }
}
struct DashboardRoot: View {
    @ObservedObject var model: DashboardPresentation
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.snapshot.section {
            case "notifications": DashboardNotificationSettings()
            case "appearance": appearance
            case "help": help
            default: EmptyView()
            }
            if !model.snapshot.notice.isEmpty { Text(model.snapshot.notice).dashboardNote().accessibilityAddTraits(.updatesFrequently) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { geometry in Color.clear.preference(key: DashboardHeight.self, value: geometry.size.height) })
        .onPreferenceChange(DashboardHeight.self) { model.height($0) }
        .foregroundStyle(Color(uiColor: .pairxText)).pairxTint()
        .environment(\.colorScheme, model.snapshot.dark ? .dark : .light)
    }
    private var appearance: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProfileGroup(Strings.Settings.theme) {
                ForEach(Array([("system", Strings.Settings.themeSystem, "circle.lefthalf.filled"), ("light", Strings.Settings.themeLight, "sun.max"), ("dark", Strings.Settings.themeDark, "moon")].enumerated()), id: \.element.0) { index, item in
                    if index > 0 { ProfileDivider() }
                    ProfileRow(icon: item.2, tint: Color(uiColor: .pairxAccent), title: item.1, chevron: false, selected: model.snapshot.theme == item.0, plain: true) { model.action("theme", item.0) }
                }
            }
            ProfileGroup(footer: Strings.Home.appearanceNote) {
                ProfileCell { Toggle(Strings.Settings.haptics, isOn: Binding(get: { model.snapshot.haptics }, set: { model.action("haptics", $0) })) }
            }
        }
    }
    private var help: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProfileGroup(Brand.app, footer: Strings.Help.connectionNote) {
                ProfileCell { Text(Strings.Help.version); Spacer(); Text(model.snapshot.version).foregroundStyle(Color(uiColor: .pairxMuted)) }
                ProfileDivider(inset: 16)
                ProfileCell { Text(Strings.Help.mode); Spacer(); Text(model.snapshot.preview ? Strings.Settings.demonstration : Strings.Help.mobileAccount).foregroundStyle(Color(uiColor: .pairxMuted)) }
            }
            ProfileGroup(footer: Strings.Help.noSecrets) {
                ProfileRow(icon: "safari", tint: Color(uiColor: .pairxAccent), title: Strings.Help.website, plain: true) { model.action("website") }
                ProfileDivider(inset: 52)
                // The list itself is in the iPhone's Settings → Zeyt → «Лицензии».
                ProfileRow(icon: "doc.plaintext", tint: Color(uiColor: .pairxAccent), title: Strings.Help.licenses, plain: true) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
        }
    }
}
/// The phone's notifications for messages; lesson reminders went with the study screens.
struct DashboardNotificationSettings: View {
    @State private var showsText = ChatPushShared.showsText()
    @State private var banners = InAppAlerts.isOn(.banners)
    @State private var sound = InAppAlerts.isOn(.sound)
    @State private var vibrate = InAppAlerts.isOn(.vibrate)
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // The chat's notifications are the phone's own: this applies at once, without «Сохранить», as on Android.
            ProfileGroup(Strings.ChatList.sectionMessages, footer: Strings.Notify.textNote) {
                ProfileCell { Toggle(Strings.Notify.showText, isOn: $showsText) }
            }
            .onChange(of: showsText) { AppNotifications.shared.setShowsText($0) }
            // While the app is open.
            ProfileGroup(Strings.Notify.inApp, footer: Strings.Notify.inAppNote) {
                ProfileCell { Toggle(Strings.Notify.inAppBanners, isOn: $banners) }
                ProfileDivider(inset: 16)
                ProfileCell { Toggle(Strings.Notify.inAppSound, isOn: $sound) }
                ProfileDivider(inset: 16)
                ProfileCell { Toggle(Strings.Notify.inAppVibrate, isOn: $vibrate) }
            }
            .onChange(of: banners) { InAppAlerts.set(.banners, $0) }
            .onChange(of: sound) { InAppAlerts.set(.sound, $0) }
            .onChange(of: vibrate) { InAppAlerts.set(.vibrate, $0) }
        }
    }
}
