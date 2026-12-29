import SwiftUI

/// The logo (the wave) and the launch animation, drawn from elapsed time so every frame is a pure function of the clock. Timings follow the React Native launch screen.
enum AppBrand {
    /// The app icon's background (assets/branding/make-icons.swift): graphite, so the tile keeps its edge on the black page.
    static let gradient = LinearGradient(colors: [Color(white: 0x29 / 255), Color(white: 0x12 / 255)], startPoint: .top, endPoint: .bottom)
    /// The wave with the margins it has on the app icon. It ships with the app; a system symbol stands in if the resource is missing.
    static let mark: Image = {
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/zeyt-wave-glyph.png").path ?? ""
        return UIImage(contentsOfFile: path).map { Image(uiImage: $0.withRenderingMode(.alwaysTemplate)) } ?? Image(systemName: "water.waves")
    }()
    static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
    static func easeOut(_ t: Double) -> Double { 1 - pow(1 - clamp(t), 3) }
    /// A value that runs 0→1 after `delay` over `duration`.
    static func timed(_ time: Double, delay: Double, duration: Double) -> Double { easeOut((time - delay) / duration) }
    /// An under-damped spring from 0 to 1, as Reanimated's withSpring.
    static func spring(_ time: Double, delay: Double, damping: Double, stiffness: Double, mass: Double) -> Double {
        let t = time - delay
        guard t > 0 else { return 0 }
        let natural = (stiffness / mass).squareRoot(), ratio = damping / (2 * (stiffness * mass).squareRoot())
        let damped = natural * (1 - ratio * ratio).squareRoot()
        return 1 - exp(-ratio * natural * t) * (cos(damped * t) + ratio * natural / damped * sin(damped * t))
    }
    /// A gentle back-and-forth between 0 and 1.
    static func sway(_ time: Double, delay: Double, period: Double) -> Double {
        let t = time - delay
        guard t > 0 else { return 0 }
        return 0.5 - 0.5 * cos(.pi * t / period)
    }
}
/// Runs `content` with the seconds since it appeared; with Reduce Motion it is drawn once, settled.
private struct AppClock<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @ViewBuilder let content: (_ time: Double, _ still: Bool) -> Content
    var body: some View {
        if reduceMotion { content(60, true) }
        else { TimelineView(.animation) { timeline in content(timeline.date.timeIntervalSince(start), false) }.onAppear { start = Date() } }
    }
}

/// The app icon as a tile: the wave rolls in once, then sways gently.
struct AppMark: View {
    let size: CGFloat
    var body: some View {
        AppClock { time, still in
            let enter = still ? 1 : AppBrand.spring(time, delay: 0.15, damping: 9, stiffness: 90, mass: 0.9)
            let glide = still ? 0 : AppBrand.sway(time, delay: 1, period: 2.2)
            let back = (1 - enter) * size * 0.2
            AppBrand.mark.resizable().scaledToFit().foregroundStyle(.white)
                .scaleEffect(0.62 + 0.38 * enter).rotationEffect(.degrees((1 - enter) * -16 + glide * -2.5))
                .offset(x: -back + glide * size * 0.012, y: back * 0.8 - glide * size * 0.03).opacity(min(1, enter * 4))
                .frame(width: size, height: size).background(AppBrand.gradient).clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Launch: the wave draws itself and becomes the logo (PairxAnimation), with no wordmark. With nobody
/// signed in the same screen stays and becomes the welcome: «Загрузка» fades and `controls`
/// (create an account, sign in) rise at the bottom, the wave untouched. Signed in, the tabs follow it.
struct AppLoading: View {
    /// Still loading: «Загрузка» shows, and after ten seconds the slow notice.
    var waiting = true
    /// What the welcome offers at the bottom once loading is over.
    var controls: AnyView? = nil
    private let markSize: CGFloat = 176
    /// How far above the centre the wave stands: half the buttons' band at the bottom.
    private static let lift: CGFloat = 60
    @State private var slow = false
    var body: some View {
        AppClock { time, still in
            // Signed in, the wave stands still from the first frame and the chats open once loaded (AppSession.returning);
            // «Загрузка» comes only if that takes a while.
            let quick = AppSession.returning
            let intro = still ? 1 : quick ? AppBrand.timed(time, delay: 0.8, duration: 0.3) : AppBrand.timed(time, delay: 0.95, duration: 0.8)
            let glide = still ? 0 : AppBrand.sway(time, delay: quick ? 1.1 : 1.9, period: 1.9)
            // The wave centred on the room above the welcome's buttons from the very first frame, so nothing moves when
            // they come.
            PairxAnimationImage(animation: .launch, still: AppSession.returning).frame(width: markSize, height: markSize).accessibilityHidden(true)
                .overlay { below(intro: intro, glide: glide).offset(y: markSize / 2 + 34) }
                .offset(y: -Self.lift)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if waiting, slow { Text(Strings.Launch.slow).font(.caption).foregroundStyle(Color(uiColor: .pairxMuted)).padding(.horizontal, 28).padding(.bottom, 24) }
                }
        }
        .overlay(alignment: .bottom) {
            if let controls { controls.transition(.opacity.combined(with: .offset(y: 18))) }
        }
        .animation(.easeOut(duration: 0.45), value: waiting)
        .task { try? await Task.sleep(nanoseconds: 10_000_000_000); slow = true }
    }
    private func below(intro: Double, glide: Double) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                Circle().fill(Color(uiColor: .pairxAccent)).frame(width: 5, height: 5).opacity(0.4 + glide * 0.6).accessibilityHidden(true)
                Text(Strings.Launch.loading).font(.system(size: 13)).foregroundStyle(Color(uiColor: .pairxMuted))
            }.opacity(waiting ? AppBrand.clamp((intro - 0.55) / 0.45) : 0).accessibilityHidden(!waiting)
                .accessibilityElement(children: .combine).accessibilityLabel(Strings.Launch.loading)
        }.dynamicTypeSize(.large)
    }
}
