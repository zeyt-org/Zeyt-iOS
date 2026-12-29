import SwiftUI
import UIKit

/// «Игры»: the catalog's games (`category = games`) on a screen of their own, drawn as an arcade — a
/// pink-to-cyan backdrop, a chunky white wordmark with a pink extrusion and a dark outline, sticker cards with hard
/// shadows. Opened from «Профиль → Приложения» and from the «Игры» chip of the apps' screen, which keeps its own action
/// (send to the chat, start in the video chat or open for oneself). Pairx's own games, all played together in a chat,
/// come first as large cards; the rest of the catalog's games follow in a grid. A card opens the game's page.
struct GamesView: View {
    let backend: any AppsBackend
    /// The action of a card's button: «Играть» opens the game for oneself; from a chat it is «Отправить».
    var action = Strings.Apps.play
    let play: (CatalogApp) -> Void
    /// The page's «Отправить»; nil where there is nowhere to send a game.
    var send: ((CatalogApp) -> Void)?
    let open: (CatalogApp) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CatalogModel()

    private var dark: Bool { scheme == .dark }
    private var together: [CatalogApp] { model.apps.filter(\.isOfficial) }
    private var others: [CatalogApp] { model.apps.filter { !$0.isOfficial } }

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                GamesHero()
                if !model.loaded {
                    ProgressView().controlSize(.large).tint(.white).padding(.top, 20)
                } else if model.apps.isEmpty {
                    if let problem = model.problem {
                        notice(title: Strings.Games.unavailable, text: problem, retry: true)
                    } else {
                        notice(title: Strings.Games.none, text: Strings.Games.noneNote, retry: false)
                    }
                } else {
                    if !together.isEmpty {
                        section(Strings.Games.together) {
                            VStack(spacing: 16) { ForEach(together) { wide($0) } }
                        }
                    }
                    if !others.isEmpty {
                        section(together.isEmpty ? Strings.Games.all : Strings.Games.more) {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                                ForEach(others) { tile($0) }
                            }
                        }
                    }
                    if let problem = model.problem {
                        Text(problem).font(.footnote.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center).arcadeOutline(1)
                    }
                    if model.next != nil {
                        Button(model.loading ? Strings.Common.loading : Strings.Common.showMore) { Task { await model.load(backend, query: "", category: "games", more: true) } }
                            .buttonStyle(ArcadeButtonStyle(fill: Arcade.cyan, text: Arcade.ink))
                            .disabled(model.loading)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Arcade.backdrop(dark: dark).ignoresSafeArea())
        .navigationTitle(Strings.Games.title).navigationBarTitleDisplayMode(.inline)
        // The wordmark is the title. The system chevron's glass takes the backdrop's pink and fades into it, so the bar
        // stays (hiding it made the screen under it jump on the way back, in the apps' sheet) but is see-through and
        // carries the arcade's own way back; the edge swipe stays (EdgeSwipeBack, as friends).
        .navigationBarBackButtonHidden(true)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } }
        .modifier(ArcadeBackItem { dismiss() })
        .background(EdgeSwipeBack().allowsHitTesting(false))
        .task { if !model.loaded { await model.load(backend, query: "", category: "games") } }
    }

    // MARK: Parts

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 24, weight: .black, design: .rounded)).italic().foregroundStyle(.white)
                .arcadeOutline(2).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A game played together: its icon, name and line, the action on the right.
    private func wide(_ app: CatalogApp) -> some View {
        HStack(spacing: 12) {
            NavigationLink { page(app) } label: {
                HStack(spacing: 14) {
                    ArcadeIcon(app: app, size: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        title(app)
                        if let summary = app.summary, !summary.isEmpty {
                            Text(summary).font(.subheadline).foregroundStyle(Arcade.muted(dark: dark)).lineLimit(2).multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action) { play(app) }.buttonStyle(ArcadeButtonStyle()).accessibilityLabel("\(action) «\(app.name)»")
        }
        .padding(14)
        .arcadeCard(dark: dark)
    }

    /// A game of the grid: the icon over its name, the action under them.
    private func tile(_ app: CatalogApp) -> some View {
        VStack(spacing: 12) {
            NavigationLink { page(app) } label: {
                VStack(spacing: 8) {
                    ArcadeIcon(app: app, size: 64)
                    title(app).multilineTextAlignment(.center)
                    Text(app.summary ?? " ").font(.footnote).foregroundStyle(Arcade.muted(dark: dark)).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { play(app) } label: { Text(action).frame(maxWidth: .infinity) }
                .buttonStyle(ArcadeButtonStyle()).accessibilityLabel("\(action) «\(app.name)»")
        }
        .padding(14)
        .arcadeCard(dark: dark)
    }

    private func title(_ app: CatalogApp) -> some View {
        HStack(spacing: 5) {
            Text(app.name).font(.system(.headline, design: .rounded).weight(.heavy)).foregroundStyle(Arcade.text(dark: dark)).lineLimit(2)
            if app.isOfficial { Image(systemName: "checkmark.seal.fill").font(.subheadline).foregroundStyle(.blue).accessibilityLabel(Strings.Apps.officialLabel) }
        }
    }

    private func page(_ app: CatalogApp) -> some View { AppCatalogPage(app: app, send: send, open: open) }

    private func notice(title: String, text: String, retry: Bool) -> some View {
        VStack(spacing: 12) {
            GamesArt.empty
            Text(title).font(.system(.title3, design: .rounded).weight(.black)).foregroundStyle(Arcade.text(dark: dark))
            Text(text).font(.subheadline).foregroundStyle(Arcade.muted(dark: dark)).multilineTextAlignment(.center)
            if retry {
                Button(Strings.Common.retry) { Task { await model.load(backend, query: "", category: "games") } }.buttonStyle(ArcadeButtonStyle())
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .arcadeCard(dark: dark)
    }
}

/// The page of a game (`category = games`), wherever it opens from: what AppCatalogPage shows, in the arcade's look —
/// the backdrop, the icon in an outline, «Играть» and «Отправить» as the arcade's pills, sticker cards.
struct ArcadeGamePage: View {
    let app: CatalogApp
    var send: ((CatalogApp) -> Void)?
    let open: (CatalogApp) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var dark: Bool { scheme == .dark }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 12) {
                    ArcadeIcon(app: app, size: 112, line: 4)
                        .background(RoundedRectangle(cornerRadius: 112 * 0.24, style: .continuous).fill(Arcade.ink).offset(y: 6))
                        .rotationEffect(.degrees(-4))
                        .padding(.bottom, 6)
                    Text(app.name).font(.system(size: 32, weight: .black, design: .rounded)).italic().foregroundStyle(.white)
                        .multilineTextAlignment(.center).arcadeOutline(2).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        Text(app.isOfficial ? Strings.Games.officialBy : app.publisher.map { Strings.Games.by($0) } ?? Strings.Games.userGame)
                            .font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(.white).arcadeOutline(1)
                        if app.isOfficial {
                            Image(systemName: "checkmark.seal.fill").font(.subheadline).foregroundStyle(.white, .blue)
                                .accessibilityLabel(Strings.Apps.officialLabel)
                        }
                    }
                }
                .padding(.top, 8)
                HStack(spacing: 12) {
                    Button { open(app) } label: { Text(Strings.Apps.play).font(.system(.headline, design: .rounded).weight(.heavy)).frame(maxWidth: .infinity) }
                        .buttonStyle(ArcadeButtonStyle())
                    if let send {
                        Button { send(app) } label: {
                            Label(Strings.Chat.send, systemImage: "paperplane.fill").font(.system(.headline, design: .rounded).weight(.heavy)).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(ArcadeButtonStyle(fill: Arcade.cyan, text: Arcade.ink))
                    }
                }
                if let summary = app.summary, !summary.isEmpty {
                    Text(summary).font(.body).foregroundStyle(Arcade.text(dark: dark)).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16).arcadeCard(dark: dark)
                }
                VStack(alignment: .leading, spacing: 10) {
                    VStack(spacing: 0) {
                        if let category = app.category_title { row(Strings.Moderation.category, category); divider }
                        row(Strings.Moderation.versionLabel, "\(app.version)")
                        divider
                        Button {
                            UIPasteboard.general.string = app.link
                            copied = true
                        } label: {
                            Label(copied ? Strings.Common.linkCopied : Strings.Common.copyLink, systemImage: copied ? "checkmark" : "link")
                                .font(.system(.body, design: .rounded).weight(.bold)).foregroundStyle(dark ? Arcade.cyan : Arcade.pink)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .task(id: copied) {
                            guard copied else { return }
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if !Task.isCancelled { copied = false }
                        }
                    }
                    .arcadeCard(dark: dark)
                    Text(app.isOfficial ? Strings.Games.officialNote
                         : Strings.Games.authorNote)
                        .font(.footnote.weight(.semibold)).foregroundStyle(.white).arcadeOutline(1).padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Arcade.backdrop(dark: dark).ignoresSafeArea())
        .navigationTitle(app.name).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } }
        .modifier(ArcadeBackItem { dismiss() })
        .background(EdgeSwipeBack().allowsHitTesting(false))
    }

    private var divider: some View { Rectangle().fill(Arcade.ink.opacity(dark ? 0.6 : 0.12)).frame(height: 1.5).padding(.leading, 16) }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(.body, design: .rounded).weight(.semibold)).foregroundStyle(Arcade.text(dark: dark))
            Spacer(minLength: 8)
            Text(value).font(.system(.body, design: .rounded).weight(.heavy)).foregroundStyle(Arcade.muted(dark: dark))
        }
        .padding(.horizontal, 16).frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
}

/// The arcade's way back in the bar's leading place: a white disc with an outline and a hard shadow, without the bar's
/// own glass around it on iOS 26.
private struct ArcadeBackItem: ViewModifier {
    let back: () -> Void

    private var button: some View {
        Button(action: back) {
            Image(systemName: "chevron.left").font(.system(size: 17, weight: .black)).foregroundStyle(Arcade.ink)
                .frame(width: 42, height: 42)
                .background(Circle().fill(.white))
                .overlay(Circle().stroke(Arcade.ink, lineWidth: 2.5))
                .background(Circle().fill(Arcade.ink).offset(y: 3))
                .padding(.bottom, 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Strings.Common.back)
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.toolbar { ToolbarItem(placement: .navigationBarLeading) { button }.sharedBackgroundVisibility(.hidden) }
        } else {
            content.toolbar { ToolbarItem(placement: .navigationBarLeading) { button } }
        }
    }
}

/// The top of the screen: the owner's emblem over the «ИГРЫ» wordmark and its speed lines.
private struct GamesHero: View {
    var body: some View {
        VStack(spacing: 14) {
            // Large, and close to the wordmark: the animation's canvas has room round the cabinet for its glow.
            GamesArt.emblem.padding(.top, -34).padding(.bottom, -18)
            ArcadeWordmark(text: Strings.Games.wordmark, size: 66)
                .background(alignment: .trailing) { SpeedLines().offset(x: 54, y: 14) }
            Text(Strings.Games.tagline).font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(.white)
                .multilineTextAlignment(.center).arcadeOutline(1.5)
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity)
    }
}

/// «Профиль → Приложения»: the way to the games, a small piece of the arcade among the profile's groups.
struct GamesBanner: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            GamesArt.badge
            VStack(alignment: .leading, spacing: 2) {
                ArcadeWordmark(text: Strings.Games.wordmark, size: 30)
                Text(Strings.Games.taglineShort).font(.system(.footnote, design: .rounded).weight(.bold)).foregroundStyle(.white).arcadeOutline(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.system(size: 15, weight: .black)).foregroundStyle(Arcade.ink)
                .frame(width: 32, height: 32).background(Circle().fill(.white)).overlay(Circle().stroke(Arcade.ink, lineWidth: 2.5))
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Arcade.backdrop(dark: scheme == .dark), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Arcade.ink, lineWidth: 3))
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Arcade.ink).offset(y: 5))
        .padding(.bottom, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Strings.Games.title)
        .accessibilityHint(Strings.Games.hint)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - The arcade's look

/// The arcade's colours: hot pink, cyan and a deep violet ink for outlines and hard shadows.
enum Arcade {
    static let pink = Color(red: 1, green: 0.17, blue: 0.56)
    static let cyan = Color(red: 0.2, green: 0.87, blue: 0.92)
    static let ink = Color(red: 0.13, green: 0.05, blue: 0.22)

    /// Pink to cyan; in the dark theme the same hues, deep enough not to glare beside the rest of Pairx.
    static func backdrop(dark: Bool) -> LinearGradient {
        let colors = dark
            ? [Color(red: 0.42, green: 0.07, blue: 0.28), Color(red: 0.2, green: 0.12, blue: 0.35), Color(red: 0.04, green: 0.3, blue: 0.37)]
            : [Color(red: 0.97, green: 0.18, blue: 0.58), Color(red: 0.76, green: 0.49, blue: 0.73), Color(red: 0.24, green: 0.87, blue: 0.92)]
        return LinearGradient(colors: colors, startPoint: UnitPoint(x: 0, y: 0.2), endPoint: UnitPoint(x: 1, y: 0.8))
    }
    static func card(dark: Bool) -> Color { dark ? Color(red: 0.15, green: 0.1, blue: 0.25) : .white }
    static func text(dark: Bool) -> Color { dark ? .white : ink }
    static func muted(dark: Bool) -> Color { dark ? Color.white.opacity(0.68) : ink.opacity(0.62) }
}

/// the design for the screen: the cabinet and the banner's joystick are animations of the owner's SVGs
/// (`PairxAnimation.gamesArcade`, `.gamesJoystick`); the empty screen's PNG has not come yet, a keycap with a system
/// symbol stands in while it is missing.
@MainActor private enum GamesArt {
    static var emblem: some View { PairxAnimationImage(animation: .gamesArcade).frame(width: 180, height: 180).accessibilityHidden(true) }
    static var badge: some View { PairxAnimationImage(animation: .gamesJoystick).frame(width: 70, height: 70).accessibilityHidden(true) }
    static var empty: some View { art("games-empty", side: 84, symbol: "dice.fill", color: Arcade.pink) }

    private static var cache: [String: UIImage] = [:]

    private static func image(_ name: String) -> UIImage? {
        if let image = cache[name] { return image }
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/\(name).png").path ?? ""
        let image = UIImage(contentsOfFile: path)
        if let image { cache[name] = image }
        return image
    }

    @ViewBuilder private static func art(_ name: String, side: CGFloat, symbol: String, color: Color) -> some View {
        if let image = image(name) {
            Image(uiImage: image).resizable().scaledToFit().frame(width: side * 1.3, height: side * 1.3).accessibilityHidden(true)
        } else {
            ArcadeKeycap(symbol: symbol, color: color, side: side)
        }
    }
}

/// White chunky letters with a pink extrusion, a cyan edge and a dark outline around it all.
struct ArcadeWordmark: View {
    let text: String
    var size: CGFloat = 64

    var body: some View {
        let font = Font.system(size: size, weight: .black, design: .rounded).italic()
        let depth = max(2, Int(size / 11))
        let step = size / 40
        let outline = max(1.5, size / 24)
        ZStack {
            ForEach(Array((1...depth).reversed()), id: \.self) { k in
                Text(text).font(font).foregroundStyle(Arcade.pink).offset(x: CGFloat(k) * step * 0.5, y: CGFloat(k) * step)
            }
            Text(text).font(font).foregroundStyle(Arcade.cyan).offset(x: -outline * 1.2)
            Text(text).font(font).foregroundStyle(.white)
        }
        .fixedSize()
        .arcadeOutline(outline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.capitalized)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Pink, cyan and white dashes trailing behind the wordmark.
private struct SpeedLines: View {
    private let lines: [(width: CGFloat, inset: CGFloat, color: Color)] = [
        (46, 10, Arcade.pink), (30, 0, Arcade.cyan), (54, 18, .white), (34, 4, Arcade.pink), (42, 22, Arcade.cyan),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(lines.indices, id: \.self) { i in
                Capsule().fill(lines[i].color.opacity(0.85)).frame(width: lines[i].width, height: 4).padding(.leading, lines[i].inset)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A keyboard key in the arcade's colours with a white symbol: the stand-in for the design.
struct ArcadeKeycap: View {
    let symbol: String
    var color: Color = Arcade.cyan
    var side: CGFloat = 80

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.26, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: side * 0.42, weight: .black))
            .foregroundStyle(.white)
            .arcadeOutline(max(1.5, side / 40))
            .frame(width: side, height: side)
            .background(shape.fill(LinearGradient(colors: [color.opacity(0.75), color], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.inset(by: side * 0.08).stroke(Color.white.opacity(0.35), lineWidth: max(1.5, side / 30)))
            .overlay(shape.stroke(Arcade.ink, lineWidth: max(2.5, side / 24)))
            .background(shape.fill(Arcade.ink).offset(y: side / 12))
            .rotationEffect(.degrees(-6))
            .padding(.bottom, side / 12)
            .accessibilityHidden(true)
    }
}

/// An app's icon framed by the arcade's outline.
private struct ArcadeIcon: View {
    let app: CatalogApp
    let size: CGFloat
    var line: CGFloat = 3

    var body: some View {
        GameIcon(app: app, size: size)
            .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(Arcade.ink, lineWidth: line))
    }
}

/// A game's icon on the arcade's screens: Pairx's own games with an animated icon play it, the rest
/// show the catalog's picture as everywhere else.
private struct GameIcon: View {
    let app: CatalogApp
    let size: CGFloat

    /// The animated icons of our own games are not in this repository.
    private var animation: PairxAnimation? { nil }

    var body: some View {
        if let animation {
            PairxAnimationImage(animation: animation)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .accessibilityHidden(true)
        } else {
            AppIconView(name: app.name, size: size, icon: app.icon)
        }
    }
}

/// A pill button with an outline and a hard shadow that it sinks into when pressed.
struct ArcadeButtonStyle: ButtonStyle {
    var fill: Color = Arcade.pink
    var text: Color = .white
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(.subheadline, design: .rounded).weight(.heavy))
            .foregroundStyle(text)
            .lineLimit(1)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Capsule().fill(fill))
            .overlay(Capsule().stroke(Arcade.ink, lineWidth: 2.5))
            .background(Capsule().fill(Arcade.ink).offset(y: pressed ? 1 : 4))
            .offset(y: pressed ? 3 : 0)
            .padding(.bottom, 4)
            .opacity(enabled ? 1 : 0.6)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: pressed)
    }
}

extension View {
    /// A hard outline in the arcade's ink around whatever is drawn.
    func arcadeOutline(_ width: CGFloat) -> some View {
        compositingGroup()
            .shadow(color: Arcade.ink, radius: 0, x: width, y: 0)
            .shadow(color: Arcade.ink, radius: 0, x: -width, y: 0)
            .shadow(color: Arcade.ink, radius: 0, x: 0, y: width)
            .shadow(color: Arcade.ink, radius: 0, x: 0, y: -width)
    }

    /// A sticker card: the theme's fill, a thick outline and a hard shadow under it.
    func arcadeCard(dark: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return background(shape.fill(Arcade.card(dark: dark)))
            .overlay(shape.stroke(Arcade.ink, lineWidth: 3))
            .background(shape.fill(Arcade.ink).offset(y: 6))
            .padding(.bottom, 6)
    }
}
