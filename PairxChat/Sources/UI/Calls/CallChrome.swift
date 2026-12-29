import SwiftUI

// What stands over the picture of a call, the same in a personal call and in a group one: round glass buttons with nothing
// under them, a bar with the name and the time, and «Ещё» with everything a call is not run with every minute. With a
// picture on the screen all of it leaves after a moment and comes back with a tap, as in FaceTime.

/// Whether the buttons of a call are on the screen. They leave by themselves only while there is a picture to look at.
@MainActor final class CallControlsState: ObservableObject {
    @Published private(set) var shown = true
    /// Seconds without a touch before the buttons leave.
    static let patience: TimeInterval = 4
    private var picture = false
    private var held: Set<String> = []
    private var timer: Task<Void, Never>?

    /// There is a picture to look at, and nothing on the screen asks for an answer.
    func watch(_ picture: Bool) {
        guard self.picture != picture else { return }
        self.picture = picture
        touched()
    }
    /// A menu or a sheet is open: the buttons stay until it closes.
    func hold(_ reason: String, _ on: Bool) {
        if on { held.insert(reason) } else { held.remove(reason) }
        touched()
    }
    /// A tap on the picture.
    func toggle() { if shown, picture { hide() } else { touched() } }
    /// Something was pressed, or changed: the buttons are here, and the wait begins again.
    func touched() {
        timer?.cancel()
        set(true)
        // VoiceOver and Switch Control find the buttons by going through them: those never leave by themselves.
        guard picture, held.isEmpty, !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.patience * 1_000_000_000))
            if !Task.isCancelled { self?.set(false) }
        }
    }
    private func hide() { timer?.cancel(); set(false) }
    private func set(_ on: Bool) { if shown != on { shown = on } }
}

extension View {
    /// Glass shapes near each other are drawn together, and flow into one another as they come and go.
    @ViewBuilder func callGlassGroup(spacing: CGFloat = 8) -> some View {
        if #available(iOS 26.0, *) { GlassEffectContainer(spacing: spacing) { self } } else { self }
    }
    /// Gone from the eye, from touches and from VoiceOver, with its place kept: nothing beside it moves.
    func callShown(_ shown: Bool) -> some View {
        opacity(shown ? 1 : 0).allowsHitTesting(shown).accessibilityHidden(!shown)
    }
}

/// One of the round buttons a call is run with. Glass, white with a dark symbol while it is on, red to hang up. Its place and
/// size never change; its name is under it in a call without a picture, and for VoiceOver always.
struct CallButton: View {
    static let size: CGFloat = 64
    let symbol: String
    let title: String
    var on = false
    var tint: Color? = nil
    var size: CGFloat = CallButton.size
    var named = true
    /// Lines of the name: a row where some names are long gives all of them two.
    var lines = 1
    let action: () -> Void
    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: 8) {
                CallButtonFace(symbol: symbol, on: on, tint: tint, size: size)
                CallButtonName(title: title, shown: named, lines: lines)
            }
            // Glass is not hit-testable for a plain button: the whole control is.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Label { Text(title) } icon: { PairxGlyph.image(symbol, size: 24, weight: .semibold) } }
    }
}

/// Where the sound goes. With the phone alone it is the speaker, on or off; with AirPods or a car it shows the device that plays and
/// opens the system's list of them (CallAudioRoutes).
struct CallSpeakerButton: View {
    let store: CallStore
    let controls: CallControlsState
    var named = true
    @ObservedObject private var routes = CallAudioRoutes.shared
    /// The system's control lies over the button and takes its touches: the button is told of them.
    @State private var pressed = false
    var body: some View {
        let choice = routes.hasChoice
        CallButton(symbol: choice ? routes.current.symbol : store.speakerOn ? "speaker.wave.3.fill" : "speaker.fill",
                   title: choice ? routes.title : Strings.Calls.speaker, on: choice ? routes.current.kind == .speaker : store.speakerOn, named: named) {
            controls.touched()
            store.toggleSpeaker()
        }
        .scaleEffect(pressed ? 0.92 : 1).animation(.easeOut(duration: 0.15), value: pressed)
        .callRoutePicker(pressed: $pressed)
        .onChange(of: routes.picking) { controls.hold("routes", $0) }
    }
}

/// «Вы говорите, но микрофон выключен», with the way to turn it on.
struct CallMutedTalkNote: View {
    let unmute: () -> Void
    @ObservedObject private var talk = CallMutedTalk.shared
    var body: some View {
        ZStack {
            if talk.mutedTalking { CallNote(symbol: "mic.slash.fill", text: Strings.Calls.mutedTalking, action: (Strings.Calls.unmute, unmute)) }
        }
        .animation(.easeInOut(duration: 0.3), value: talk.mutedTalking)
        .onChange(of: talk.mutedTalking) { if $0 { UIAccessibility.post(notification: .announcement, argument: Strings.Calls.mutedTalking) } }
    }
}

struct CallButtonFace: View {
    let symbol: String
    var on = false
    var tint: Color? = nil
    var size: CGFloat = CallButton.size
    var body: some View {
        PairxGlyph.image(symbol, size: size * 0.36, weight: .semibold)
            .foregroundStyle(on ? Color.black : Color.white)
            // The slash of the microphone and the camera draws itself across, the speaker's waves come out.
            .callSymbolTransition(value: symbol)
            .frame(width: size, height: size)
            .callGlass(Circle(), tint: on ? .white : tint)
    }
}

struct CallButtonName: View {
    let title: String
    var shown = true
    var lines = 1
    var body: some View {
        Text(title).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.9)).multilineTextAlignment(.center).lineLimit(lines).minimumScaleFactor(0.7)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .contentTransition(.opacity).animation(.easeInOut(duration: 0.2), value: title)
            .opacity(shown ? 1 : 0)
    }
}

/// The buttons in their row: each in a column of its own, no wider than a hand on an iPad.
struct CallButtonRow<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .top, spacing: 0) { content }
            .frame(maxWidth: 460)
            .callGlassGroup()
            .frame(maxWidth: .infinity)
    }
}

/// A round button of the bar over a call.
struct CallRoundButton: View {
    let symbol: String
    let label: String
    /// What the button turns on is on: white with a dark symbol, as the call's own buttons are.
    var on = false
    var size: CGFloat = 44
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            PairxGlyph.image(symbol, size: size * 0.39, weight: .semibold).foregroundStyle(on ? Color.black : Color.white)
                .callSymbolTransition(value: symbol)
                .frame(width: size, height: size)
                .callGlass(Circle(), tint: on ? .white : nil)
                .frame(minWidth: 44, minHeight: 44).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The bar over a call: «Свернуть» at the left, the name with the time in the middle, up to two buttons at the right. The
/// middle stays in the middle whatever stands at the sides.
struct CallTopBar<Middle: View, Trailing: View>: View {
    let minimize: (() -> Void)?
    /// How many buttons stand at the right; the left keeps as much room.
    var buttons = 1
    @ViewBuilder let middle: Middle
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                if let minimize { CallRoundButton(symbol: "chevron.down", label: Strings.Calls.minimize, action: minimize).transition(.opacity) }
                Spacer(minLength: 0)
            }
            .frame(width: CGFloat(max(buttons, 1)) * 52 - 8)
            Spacer(minLength: 0)
            middle.layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: 8) { trailing }.frame(width: CGFloat(max(buttons, 1)) * 52 - 8, alignment: .trailing)
        }
        .frame(minHeight: 44)
        .callGlassGroup()
        .padding(.top, 4)
    }
}

/// The name and the time of a call with a picture, on glass in the bar. The lock says the call is encrypted.
struct CallTitle: View {
    let title: String
    let store: CallStore
    let status: ((Date) -> String)?
    private let phase: CallPhase
    init(title: String, store: CallStore, status: ((Date) -> String)? = nil) { self.title = title; self.store = store; self.status = status; phase = store.phase }
    var body: some View {
        VStack(spacing: 1) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            CallStatusLine(store: store, status: status).font(.caption.monospacedDigit())
                .foregroundStyle(phase == .reconnecting ? Color.orange : Color.white.opacity(0.75)).lineLimit(1)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 16).padding(.vertical, 5).frame(minHeight: 44)
        .callGlass(Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// «0:42» with the lock before it once the keys are agreed on.
struct CallStatusLine: View {
    let store: CallStore
    let status: ((Date) -> String)?
    /// What the store said as the call's screen was drawn: a new phase draws the line at once, not with the next second.
    private let phase: CallPhase
    init(store: CallStore, status: ((Date) -> String)? = nil) { self.store = store; self.status = status; phase = store.phase }
    var body: some View {
        // The store is not watched here, only read each second: the lock too.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 4) {
                if store.secure, phase == .active { Image(systemName: "lock.fill").imageScale(.small).accessibilityLabel(Strings.Calls.e2ee) }
                Text(status?(context.date) ?? store.status(at: context.date))
            }
        }
    }
}

/// A short word over a call: what a moderator did, a notice, who cannot be heard.
struct CallNote: View {
    var symbol: String? = nil
    let text: String
    var action: (title: String, run: () -> Void)? = nil
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.footnote.weight(.semibold)).accessibilityHidden(true) }
            Text(text).font(.footnote.weight(.medium)).multilineTextAlignment(action == nil ? .center : .leading)
            if let action {
                Button(action: action.run) {
                    Text(action.title).font(.footnote.weight(.semibold)).foregroundStyle(.black).fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.white))
                        .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.leading, 4).padding(.vertical, -6)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .callGlass(Capsule())
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
        .accessibilityElement(children: action == nil ? .combine : .contain)
    }
}

/// «Ещё»: what a call is not run with every minute («Добавить», «Экран» and the key's emoji moved here).
struct CallMenu: View {
    @ObservedObject var model: CallScreenModel
    @ObservedObject var controls: CallControlsState
    var people: (() -> Void)? = nil
    let keys: () -> Void
    @ObservedObject private var effects = CallSystemEffects.shared
    private var store: CallStore { model.store }

    /// There is something in it: before the answer, only a camera to turn round.
    static func offered(_ store: CallStore) -> Bool { !store.phase.ended && store.phase != .incoming && (store.phase == .active || store.phase == .reconnecting || store.local.cameraOn) }

    var body: some View {
        Menu {
            Section {
                if let people { Button(action: people) { Label(Strings.Space.members, systemImage: "person.2") } }
                if store.kind != .group, CallCenter.shared.addOffered(store) {
                    Button { model.addPeople() } label: { Label(Strings.Calls.add, systemImage: "person.badge.plus") }
                }
                if model.screenOffered {
                    Button { store.toggleScreen() } label: {
                        Label(store.local.screenOn ? Strings.Calls.stopSharing : Strings.Calls.showScreen, systemImage: "rectangle.inset.filled.and.person.filled")
                    }
                }
            }
            Section {
                if store.local.cameraOn {
                    Button { store.flipCamera() } label: { Label(store.dualOn ? Strings.Calls.dualSwap : Strings.Story.switchCamera, systemImage: "arrow.triangle.2.circlepath.camera") }
                }
                if store.dualOffered {
                    Button { store.toggleDual() } label: { Label(Strings.Calls.dualCameras, systemImage: store.dualOn ? "checkmark" : "rectangle.inset.bottomleft.filled") }
                }
                // The system's own panels, those of Control Center.
                if effects.videoEffects { Button { effects.openVideoEffects() } label: { Label(Strings.Calls.videoEffects, systemImage: "camera.filters") } }
                if effects.microphoneModes, store.phase == .active { Button { effects.openMicrophoneModes() } label: { Label(Strings.Calls.micMode, systemImage: "waveform.badge.mic") } }
            }
            if store.phase == .active { Section { CallCaptionsButton(model: model.captions) } }
            if store.phase == .active, store.app != nil || CallCenter.shared.appsOffered() {
                Section {
                    Button { CallCenter.shared.appButton() } label: {
                        Label(Strings.Moderation.app, systemImage: store.app != nil ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                    }
                }
            }
            if !store.emoji.isEmpty {
                Section {
                    Button(action: keys) {
                        Text(Strings.Calls.e2ee)
                        Text(store.emoji.joined(separator: " "))
                        Image(systemName: store.secure ? "lock.fill" : "lock.open")
                    }
                    .accessibilityLabel(Strings.Calls.keyA11y(store.emoji.joined(separator: " ")))
                    .accessibilityHint(Strings.Calls.keyHint)
                }
            }
        } label: {
            PairxGlyph.image("ellipsis", size: 17, weight: .semibold).foregroundStyle(Color.white).frame(width: 44, height: 44)
                .callGlass(Circle()).contentShape(Circle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel(Strings.Chat.more)
        // The menu says nothing of being opened: the touch that opens it holds the buttons for as long as a menu is read.
        .simultaneousGesture(TapGesture().onEnded { effects.refresh(); controls.reading() })
    }
}

extension CallControlsState {
    /// A menu was opened: long enough to read it, unless something else is touched first.
    func reading() {
        hold("menu", true)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            self?.hold("menu", false)
        }
    }
}

/// A camera that floats over a call: a drag throws it to the nearest corner. `insets` — what the bar and the buttons take at
/// the top and the bottom of `size`; as they leave, the camera moves into their room.
struct CallFloatingCorner<Content: View>: View {
    let size: CGSize
    let content: CGSize
    let insets: (top: CGFloat, bottom: CGFloat)
    let corner: Int
    /// Another place and scale while the call is folded (CallDirectCorner).
    var folded: (place: CGPoint, scale: CGFloat)? = nil
    let moved: (Int) -> Void
    @ViewBuilder let view: Content
    @State private var drag: CGSize = .zero

    var body: some View {
        let half = CGSize(width: content.width / 2, height: content.height / 2), margin: CGFloat = 12
        let left = margin + half.width, right = size.width - margin - half.width
        let top = insets.top + half.height, bottom = size.height - insets.bottom - half.height
        let corners = [CGPoint(x: left, y: top), CGPoint(x: right, y: top), CGPoint(x: left, y: bottom), CGPoint(x: right, y: bottom)]
        let base = corners[corner]
        let place = folded?.place ?? CGPoint(x: base.x + drag.width, y: base.y + drag.height)
        view
            .scaleEffect(folded?.scale ?? 1)
            .position(place)
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { drag = $0.translation }
                .onEnded { value in
                    let point = CGPoint(x: base.x + value.predictedEndTranslation.width, y: base.y + value.predictedEndTranslation.height)
                    let nearest = corners.indices.min { hypot(corners[$0].x - point.x, corners[$0].y - point.y) < hypot(corners[$1].x - point.x, corners[$1].y - point.y) } ?? corner
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { moved(nearest); drag = .zero }
                })
    }
}

/// My camera's own button, on its picture: which of the phone's cameras it is.
struct CallFlipButton: View {
    let store: CallStore
    var body: some View {
        CallRoundButton(symbol: "arrow.triangle.2.circlepath.camera", label: store.dualOn ? Strings.Calls.dualSwap : Strings.Story.switchCamera, size: 34) { store.flipCamera() }
    }
}

/// The captions over the buttons, telling the screen how high they stand. A folded call has none, and hears nobody for them.
struct CallCaptionsPlace: View {
    @ObservedObject var model: CallScreenModel
    var body: some View {
        if !model.away {
            CallCaptionsView(model: model.captions)
                .frame(maxWidth: 460)
                .background(GeometryReader { place in
                    Color.clear
                        .onAppear { model.captionsHeight = place.size.height }
                        .onChange(of: place.size.height) { model.captionsHeight = $0 }
                })
                .onDisappear { model.captionsHeight = 0 }
        }
    }
}
