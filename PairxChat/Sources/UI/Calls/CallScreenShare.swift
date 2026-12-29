import SwiftUI
#if canImport(LiveKit)
import LiveKit
#endif

// Screens shown in a call: someone's screen on the call's screen, whole and never cropped; the viewer that
// opens it to zoom and to turn; the strip that says my own screen is shown. The Mac and the desktop app publish theirs as
// the room's `screen_share` track, and so does the phone (LiveKitCallMedia.setScreen, Broadcast).

/// Which shown screen the viewer has open: the media identity of who shows it.
struct CallScreenRef: Identifiable { let id: String }

/// A screen someone shows, whole: bars at the sides rather than a cropped edge. In the demo, a drawn desktop.
struct CallSharedScreen: View {
    @ObservedObject var model: CallScreenModel
    let participant: CallParticipant
    /// In the system's picture in picture (CallVideo.layer).
    var layer = false
    var body: some View {
        #if canImport(LiveKit)
        if let media = model.media as? LiveKitCallMedia {
            if let track = media.screen(for: participant.id) {
                SwiftUIVideoView(track, layoutMode: .fit, mirrorMode: .off, renderMode: layer ? .sampleBuffer : .auto)
            } else {
                // Shown, but its picture has not come yet.
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            DemoScreen(participant: participant)
        }
        #else
        DemoScreen(participant: participant)
        #endif
    }
}

/// The demo has no screens to show: a drawn desktop with a window stands in, wide as a computer's.
struct DemoScreen: View {
    let participant: CallParticipant
    var body: some View {
        let colors = CallImages.colors(CallImages.face(participant), id: participant.userID)
        GeometryReader { geometry in
            let unit = geometry.size.width / 320
            ZStack {
                LinearGradient(colors: [colors[0], colors[1]], startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4 * unit) {
                        ForEach([Color.red, Color.yellow, Color.green], id: \.self) { Circle().fill($0).frame(width: 6 * unit, height: 6 * unit) }
                        Spacer()
                    }
                    .padding(7 * unit)
                    .background(Color(white: 0.18))
                    VStack(alignment: .leading, spacing: 7 * unit) {
                        RoundedRectangle(cornerRadius: 2 * unit).fill(.white.opacity(0.9)).frame(width: 110 * unit, height: 9 * unit)
                        ForEach(0..<4, id: \.self) { row in
                            RoundedRectangle(cornerRadius: 1.5 * unit).fill(.white.opacity(0.32)).frame(height: 5 * unit)
                                .padding(.trailing, CGFloat([10, 46, 24, 90][row]) * unit)
                        }
                        HStack(spacing: 7 * unit) {
                            ForEach(0..<3, id: \.self) { column in
                                RoundedRectangle(cornerRadius: 5 * unit).fill(colors[column % 2].opacity(0.75))
                            }
                        }
                        .padding(.top, 3 * unit)
                    }
                    .padding(11 * unit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(white: 0.1))
                }
                .clipShape(RoundedRectangle(cornerRadius: 7 * unit, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 10 * unit, y: 5 * unit)
                .padding(.horizontal, 26 * unit).padding(.vertical, 16 * unit)
            }
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

/// Whose screen it is: the mark of a shown screen and the name, on glass.
struct CallScreenLabel: View {
    let name: String
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 4 : 6) {
            Image(systemName: "rectangle.on.rectangle")
            Text(name).lineLimit(1)
        }
        .font((compact ? Font.caption2 : Font.footnote).weight(.semibold)).foregroundStyle(.white)
        .padding(.horizontal, compact ? 7 : 10).padding(.vertical, compact ? 4 : 6)
        .callGlass(Capsule())
    }
}

/// The video chat's stage: one shown screen large, above the strip of people. A tap opens it whole.
struct CallStage: View {
    @ObservedObject var model: CallScreenModel
    let presenter: CallParticipant
    let open: () -> Void
    var body: some View {
        ZStack {
            Color(white: 0.07)
            CallSharedScreen(model: model, participant: presenter)
        }
        .overlay(alignment: .bottomLeading) { CallScreenLabel(name: presenter.name).padding(8) }
        .overlay(alignment: .topTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.footnote.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).callGlass(Circle()).padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Strings.Calls.screenOf(presenter.name))
        .accessibilityHint(Strings.Calls.fullScreen)
        .accessibilityAddTraits(.isButton)
    }
}

/// Another screen shown at the same time, small in the strip: a tap brings it to the stage.
struct CallScreenThumb: View {
    @ObservedObject var model: CallScreenModel
    let presenter: CallParticipant
    let choose: () -> Void
    var body: some View {
        Button(action: choose) {
            ZStack {
                Color(white: 0.07)
                CallSharedScreen(model: model, participant: presenter)
            }
            .overlay(alignment: .bottomLeading) { CallScreenLabel(name: presenter.name, compact: true).padding(5) }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Strings.Calls.screenOf(presenter.name))
    }
}

/// «Вы показываете экран»: over the call for as long as my screen is shown, with the way to stop. The system shows its
/// own red mark in the status bar too; this one is in the call, where the person looks for it.
struct CallSharingBar: View {
    let stop: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.inset.filled.and.person.filled").font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(uiColor: .pairxAccent))
            Text(Strings.Calls.sharingScreen).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 8)
            Button(action: stop) {
                Text(Strings.Calls.stopSharing).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(Color.red, in: Capsule())
                    // The whole height of the strip takes the tap.
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 16).padding(.trailing, 6)
        .callGlass(Capsule())
        .accessibilityElement(children: .contain)
    }
}

/// A shown screen opened whole, over the call: two fingers zoom, a double tap zooms in and back, one finger moves a zoomed
/// picture. Turning the phone turns the picture, since the app itself stands upright only; the button turns it for a phone
/// whose rotation is locked. It closes by itself when the screen is no longer shown.
struct CallScreenViewer: View {
    @ObservedObject var model: CallScreenModel
    let id: String
    @Environment(\.dismiss) private var dismiss
    /// Quarter turns of the picture: 1 for a phone turned with its top to the left, -1 to the right.
    @State private var quarter = 0
    @State private var chrome = true
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    private var presenter: CallParticipant? { model.store.presenters.first { $0.id == id } }

    var body: some View {
        GeometryReader { geometry in
            let full = CGSize(width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
                              height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom)
            let turned = quarter != 0
            let size = turned ? CGSize(width: full.height, height: full.width) : full
            // Where the island and the home bar are, in the turned picture's own sides.
            let insets = geometry.safeAreaInsets
            let edge = max(insets.top, insets.bottom)
            let padding = turned ? EdgeInsets(top: 12, leading: edge, bottom: 12, trailing: edge)
                                 : EdgeInsets(top: insets.top + 4, leading: 12, bottom: insets.bottom, trailing: 12)
            ZStack {
                Color.black
                if let presenter {
                    picture(presenter, in: CGSize(width: size.width - padding.leading - padding.trailing, height: size.height))
                    if chrome { bar(presenter).padding(padding).transition(.opacity) }
                }
            }
            .frame(width: size.width, height: size.height)
            .rotationEffect(.degrees(Double(quarter) * 90))
            .position(x: full.width / 2 - insets.leading, y: full.height / 2 - insets.top)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            follow(UIDevice.current.orientation, animated: false)
        }
        .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            follow(UIDevice.current.orientation, animated: true)
        }
        .onChange(of: presenter == nil) { gone in if gone { dismiss() } }
    }

    /// The phone was turned: the picture follows it. Lying flat or upside down says nothing.
    private func follow(_ orientation: UIDeviceOrientation, animated: Bool) {
        let next: Int
        switch orientation {
        case .landscapeLeft: next = 1
        case .landscapeRight: next = -1
        case .portrait: next = 0
        default: return
        }
        turn(to: next, animated: animated)
    }

    private func turn(to next: Int, animated: Bool) {
        guard next != quarter else { return }
        withAnimation(animated ? .easeInOut(duration: 0.3) : nil) { quarter = next; scale = 1; offset = .zero }
    }

    private func picture(_ presenter: CallParticipant, in size: CGSize) -> some View {
        let zoom = min(max(scale * pinch, 1), 5)
        let moved = clamp(CGSize(width: offset.width + drag.width, height: offset.height + drag.height), zoom: zoom, in: size)
        return CallSharedScreen(model: model, participant: presenter)
            .frame(width: size.width, height: size.height)
            .scaleEffect(zoom)
            .offset(moved)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    if scale > 1 { scale = 1; offset = .zero } else { scale = 2.5 }
                }
            }
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() } }
            .gesture(MagnificationGesture()
                .updating($pinch) { value, state, _ in state = value }
                .onEnded { value in
                    let next = min(max(scale * value, 1), 5)
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        scale = next
                        offset = next == 1 ? .zero : clamp(offset, zoom: next, in: size)
                    }
                })
            // One finger moves the picture only once it is zoomed: at its own size there is nowhere to move it.
            .simultaneousGesture(DragGesture(minimumDistance: scale > 1 ? 4 : .infinity)
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    offset = clamp(CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height), zoom: scale, in: size)
                })
            .accessibilityLabel(Strings.Calls.screenOf(presenter.name))
    }

    /// A zoomed picture never leaves an empty edge behind.
    private func clamp(_ offset: CGSize, zoom: CGFloat, in size: CGSize) -> CGSize {
        let x = size.width * (zoom - 1) / 2, y = size.height * (zoom - 1) / 2
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }

    private func bar(_ presenter: CallParticipant) -> some View {
        VStack {
            HStack(spacing: 10) {
                CallRoundButton(symbol: "xmark", label: Strings.Common.close) { dismiss() }
                Spacer(minLength: 4)
                CallScreenLabel(name: presenter.name)
                Spacer(minLength: 4)
                CallRoundButton(symbol: "rotate.right", label: Strings.Calls.turnScreen, on: quarter != 0) { turn(to: quarter == 0 ? 1 : 0, animated: true) }
            }
            Spacer()
        }
    }
}
