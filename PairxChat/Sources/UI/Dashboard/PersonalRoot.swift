import SwiftUI

struct PersonalRoot: View {
    @ObservedObject var model: PersonalPresentation
    var body: some View {
        Group {
            PersonalProfile(model: model, bar: model.bar)
        }
        // No foreground style for the whole tree: it would turn destructive and action buttons into plain text.
        .pairxTint()
        .background(Color(uiColor: .appBackground))
        .environment(\.colorScheme, model.snapshot.dashboard.dark ? .dark : .light)
        .environment(\.locale, AppLanguage.locale)
    }
}
struct PersonalScroll<Content: View>: View {
    @ObservedObject var model: PersonalPresentation
    /// The fade under the bar; the profile turns it off while its cover is there.
    var topFade = true
    /// Told whether the page has scrolled past my profile's name, so the bar shows it (iOS 18 reads the scroll for this;
    /// before it the bar keeps its title hidden).
    var pastName: ((Bool) -> Void)? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Color.clear.frame(height: 0).id("top")
                    content()
                    if !model.snapshot.dashboard.notice.isEmpty { Text(model.snapshot.dashboard.notice).dashboardNote().accessibilityAddTraits(.updatesFrequently) }
                }.padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 110 + model.snapshot.bottom)
            }
                // Under the keyboard's area too: the tab is not on screen while a chat's keyboard is up, and when it
                // came back still holding that inset, the page's colour ended where the keyboard had been and the
                // rest of the screen was the window's black.
                .background { Color(uiColor: .appBackground).ignoresSafeArea() }
                .scrollDismissesKeyboard(.interactively)
                // No bar at the right edge while it scrolls, as in the chats.
                .scrollIndicators(.hidden)
                .overlay(alignment: .top) { Color.clear.frame(height: 14).pairxTopFade(dark: model.snapshot.dashboard.dark).opacity(topFade ? 1 : 0) }
                .onChange(of: model.snapshot.scrollRequest) { _ in proxy.scrollTo("top", anchor: .top) }
                .modifier(ScrolledPastName(changed: pastName))
        }
    }
}
/// The photo (128 pt) and the name under it: about 180 pt of the page's top before the name is under the bar.
private struct ScrolledPastName: ViewModifier {
    let changed: ((Bool) -> Void)?
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let changed {
            content.onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 180 } action: { _, past in changed(past) }
        } else { content }
    }
}
extension View {
    /// No bar above a tab's content, solid or translucent: the background only dims the content towards the top edge of the screen, status bar included, and is clear below the fixed controls.
    func pairxTopFade(dark: Bool, reach: CGFloat = 24) -> some View {
        background(alignment: .top) {
            GeometryReader { geometry in
                // The controls sit below the status bar; the fade starts at the very top of the screen. Inside React Native's safe area that distance is zero.
                let top = geometry.frame(in: .global).minY
                PersonalHeaderFade(dark: dark).frame(height: geometry.size.height + reach + top).offset(y: -top)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
private struct PersonalHeaderFade: UIViewRepresentable {
    let dark: Bool
    func makeUIView(context: Context) -> PersonalTopFadeView {
        let view = PersonalTopFadeView()
        view.fade.color = PairxChatPalette.resolved(dark: dark).background
        return view
    }
    func updateUIView(_ view: PersonalTopFadeView, context: Context) {
        view.fade.color = PairxChatPalette.resolved(dark: dark).background
    }
}
/// Softer than the chat, by design: below the status bar the whole height is the fade, with no near-solid
/// part above the controls. Over the status bar the top edge's three quarters, as everywhere (ChatEdgeBlurView).
final class PersonalTopFadeView: UIView {
    let fade = ChatEdgeBlurView(edge: .top)
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(fade)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// The status bar's height is known only in a window; the first layout comes before it.
    override func didMoveToWindow() { super.didMoveToWindow(); setNeedsLayout() }
    override func layoutSubviews() {
        super.layoutSubviews()
        fade.frame = bounds
        // Proportions: the strongest part over the status bar and the controls, then 64 pt of fade that ends
        // `reach` (24 pt) below them.
        fade.fadeLength = min(64, bounds.height)
        fade.solidLength = max(0, bounds.height - 64 - 12)
    }
}
/// My chat id as the chat session knows it, published once the server has said it (`ready`), so what is coloured by it
/// (my initials, my profile's backdrop) follows as soon as it is known and not at the next redraw.
@MainActor final class OwnChatID: ObservableObject {
    static let shared = OwnChatID()
    @Published private(set) var id: String?
    private var unobserve: (() -> Void)?
    private var observer: NSObjectProtocol?
    private init() {
        attach()
        observer = NotificationCenter.default.addObserver(forName: .pairxChatSession, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach() }
        }
    }
    private func attach() {
        unobserve?()
        unobserve = ChatRuntime.shared.session?.store.observe { [weak self] in self?.read() }
        read()
    }
    private func read() {
        let value = ChatRuntime.shared.session?.store.selfID
        let next = value?.isEmpty == false ? value : nil
        if next != id { id = next }
    }
}

struct PersonalAvatarImage: View {
    let value: String?
    let name: String
    var size: CGFloat = 76
    /// Another person's colour seed (their chat id); mine when nil.
    var seed: Int? = nil
    @ObservedObject private var colors = AvatarColors.shared
    /// My id comes with the chat session, which may start after the avatar is drawn: without it the initials kept the
    /// name's colour while the QR card and the tab took my own.
    @ObservedObject private var me = OwnChatID.shared
    var body: some View {
        Group {
            if let value, value.hasPrefix("data:"), let image = Self.decoded(value) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let value, let url = URL(string: value), url.scheme == "https" {
                PersonalRemoteAvatar(url: url) { initials }
            } else { initials }
        }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
    /// A photo sent inline is decoded once, not on every pass over the view (the profile passes over it while it scrolls).
    private static let photos: NSCache<NSString, UIImage> = { let cache = NSCache<NSString, UIImage>(); cache.countLimit = 8; return cache }()
    private static func decoded(_ value: String) -> UIImage? {
        if let image = photos.object(forKey: value as NSString) { return image }
        guard let data = Data(base64Encoded: String(value.split(separator: ",", maxSplits: 1).last ?? "")), let image = UIImage(data: data) else { return nil }
        photos.setObject(image, forKey: value as NSString)
        return image
    }
    private var initials: some View {
        // The look of every other avatar (UIAvatarView, FriendsAvatar): initials «тон в тон» in my own chat colour, the
        // one others see beside my messages.
        let tone = UIAvatarView.tone(forSeed: seed ?? UIAvatarView.colorSeed(id: me.id, name: name))
        return Text(UIAvatarView.initials(from: name)).font(.system(size: size * 0.36, weight: .semibold))
            .frame(width: size, height: size).foregroundStyle(Color(uiColor: tone.ink))
            .background(Color(uiColor: tone.fill))
    }
}

/// My photo by its address, kept for the app's run: AsyncImage has no cache, so the profile, the tab's avatar and the QR
/// card each loaded it again and showed the initials until it came, on every return to the profile. The chat's image cache
/// holds it, so it goes with the account's other pictures on sign-out (PairxChatMedia.reset).
private struct PersonalRemoteAvatar<Placeholder: View>: View {
    let url: URL
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?
    private var key: String { "personal-avatar|" + url.absoluteString }
    var body: some View {
        Group {
            if let image = image ?? ImageCache.shared.getFromMemory(key) { Image(uiImage: image).resizable().scaledToFill() }
            else { placeholder() }
        }
        .task(id: url) {
            if let cached = ImageCache.shared.getFromMemory(key) { image = cached; return }
            guard let (data, response) = try? await ServerRoute.shared.send(URLRequest(url: url), { try await URLSession.shared.data(for: $0) }), (response as? HTTPURLResponse)?.statusCode == 200,
                  !Task.isCancelled, let decoded = await UIImage.decodedForDisplay(data) else { return }
            ImageCache.shared.setInMemory(decoded, for: key)
            image = decoded
        }
    }
}
