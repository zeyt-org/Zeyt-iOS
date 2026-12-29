import SwiftUI

/// A personal call. With a picture it fills the screen, and the bar and the buttons leave it after a moment (CallChrome.swift);
/// without one the person stands in the middle.
struct DirectCallView: View {
    @ObservedObject var model: CallScreenModel
    @StateObject private var controls = CallControlsState()
    @State private var keysShown = false
    @State private var viewing: CallScreenRef?

    private var store: CallStore { model.store }
    private var staged: Bool { model.staged }
    /// A camera or a shown screen fills the call: the name is in the bar, else in the middle of the screen.
    private var picture: Bool { staged || model.localFull }
    private var shown: Bool { (controls.shown || !staged) && !model.away }
    /// What must be over for the buttons to leave: only a running call with a picture is just looked at.
    private var watched: Bool { staged && store.phase == .active && !model.away && model.waiting == nil && !keysShown && viewing == nil && model.adding == nil }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // A shown screen keeps inside the safe area, whole: under the island and the home bar its edges would be lost.
                CallDirectBackground(model: model).ignoresSafeArea(.all, edges: model.peerScreen ? [] : .all)
                    .contentShape(Rectangle())
                    .onTapGesture { if staged { controls.toggle() } }
                    .accessibilityHidden(true)
                if !picture { identity.padding(.horizontal, 24).padding(.bottom, 90).callShown(!model.away) }
                VStack(spacing: 10) {
                    topBar.callShown(shown)
                    notes.callShown(!model.away)
                    Spacer(minLength: 0)
                    // The call's app, as a video chat's: its plaque over the controls.
                    VideoChatAppBar(model: model).padding(.bottom, 6).callShown(shown)
                    // Read with the buttons away too, in the same place.
                    CallCaptionsPlace(model: model).padding(.bottom, 6)
                    buttons.callShown(shown)
                }
                .padding(.horizontal, 16)
                if staged && !model.cornerCameras.isEmpty {
                    CallDirectCorner(model: model, size: geometry.size, insets: geometry.safeAreaInsets, controls: shown)
                }
            }
        }
        .sheet(isPresented: $keysShown) { CallKeysSheet(emoji: store.emoji, group: false, name: store.title) }
        .sheet(item: $model.adding, onDismiss: { model.addingOverPersonal = false }) { CallAddSheet(model: model, people: $0) }
        .fullScreenCover(item: $viewing) { CallScreenViewer(model: model, id: $0.id) }
        .onAppear { controls.watch(watched) }
        .onChange(of: watched) { controls.watch($0) }
        .animation(.easeInOut(duration: 0.3), value: store.phase)
        .animation(.easeInOut(duration: 0.3), value: picture)
        .animation(.easeInOut(duration: 0.3), value: model.peerScreen)
        .animation(.easeInOut(duration: 0.3), value: store.local.screenOn)
        .animation(.easeInOut(duration: 0.3), value: store.peer?.micOn)
        .animation(.easeInOut(duration: 0.3), value: store.peer?.quality)
        .animation(.easeInOut(duration: 0.3), value: model.notice)
        .animation(.spring(response: 0.42, dampingFraction: 0.9), value: model.captionsHeight)
        .animation(.spring(response: 0.42, dampingFraction: 0.9), value: shown)
    }

    private var topBar: some View {
        let expands = model.peerScreen && store.peer != nil
        // My camera fills the call: its button has no small picture to stand on.
        let flips = !expands && store.local.cameraOn && !store.phase.ended && (!staged || model.swap)
        return CallTopBar(minimize: store.phase.ended || store.phase == .incoming ? nil : { model.onMinimize?() }, buttons: expands || flips ? 2 : 1) {
            if picture { CallTitle(title: store.title, store: store).transition(.opacity) }
        } trailing: {
            if expands, let peer = store.peer {
                // The shown screen opens whole, to zoom and to turn.
                CallRoundButton(symbol: "arrow.up.left.and.arrow.down.right", label: Strings.Calls.fullScreen) { viewing = CallScreenRef(id: peer.id) }
            } else if flips { CallFlipButton(store: store) }
            if CallMenu.offered(store) { CallMenu(model: model, controls: controls) { keysShown = true }.transition(.opacity) }
        }
    }

    /// What is worth a word even while the buttons are away.
    @ViewBuilder private var notes: some View {
        if store.local.screenOn && !store.phase.ended { CallSharingBar { store.toggleScreen() }.transition(.opacity) }
        if let notice = model.notice { CallNote(text: notice) }
        CallMutedTalkNote { pressed { model.toggleMicrophone() } }
        if store.phase == .active, let peer = store.peer {
            if peer.quality == .poor { CallNote(symbol: "wifi.exclamationmark", text: Strings.Calls.poorConnection) }
            if !peer.micOn { CallNote(symbol: "mic.slash.fill", text: Strings.Calls.peerMicOff(store.title)) }
        }
    }

    private var identity: some View {
        VStack(spacing: 14) {
            CallAvatar(name: store.title, avatarURL: store.avatarURL, size: 132, id: store.colorID)
                .background(CallWaves(phase: store.phase, size: 132))
                .padding(.bottom, 6)
            Text(store.title).font(.title.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2)
            CallStatusLine(store: store).font(.body.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
            // Why nothing rang, in a whole sentence: the status line alone reads as a failed call.
            if store.lineBusy {
                Text(Strings.Calls.busyNote(store.title)).font(.subheadline).foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center).transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var buttons: some View {
        if store.phase == .incoming {
            CallButtonRow {
                CallButton(symbol: "phone.down.fill", title: Strings.Cli.decline, tint: .red, size: 76) { store.decline() }.frame(maxWidth: .infinity)
                CallButton(symbol: store.video ? "video.fill" : "phone.fill", title: Strings.Profile.accept, tint: .green, size: 76) { model.accept() }.frame(maxWidth: .infinity)
            }
        } else if store.offersNext {
            // Nobody took it, and nothing of the call is left to control: what one does next instead.
            CallButtonRow {
                if store.mayCallAgain {
                    CallButton(symbol: store.video ? "video.fill" : "phone.fill", title: Strings.Calls.again, tint: .green, lines: 2) { CallCenter.shared.callAgain() }.frame(maxWidth: .infinity)
                }
                CallButton(symbol: "message.fill", title: Strings.Profile.message, lines: 2) { CallCenter.shared.writeInstead() }.frame(maxWidth: .infinity)
                CallButton(symbol: "waveform", title: Strings.Chat.previewVoice, lines: 2) { CallCenter.shared.voiceMessageInstead() }.frame(maxWidth: .infinity)
                CallButton(symbol: "xmark", title: Strings.Common.close, lines: 2) { CallCenter.shared.closeEnded() }.frame(maxWidth: .infinity)
            }
            .transition(.opacity)
        } else {
            // Four, from the first ring to the last word: none comes, goes or moves while the call goes on.
            CallButtonRow {
                CallSpeakerButton(store: store, controls: controls, named: !picture)
                    .frame(maxWidth: .infinity)
                CallButton(symbol: store.local.cameraOn ? "video.fill" : "video.slash.fill", title: Strings.Chat.previewVideo, on: store.local.cameraOn, named: !picture) { pressed { model.toggleCamera() } }
                    .frame(maxWidth: .infinity)
                CallButton(symbol: store.local.micOn ? "mic.fill" : "mic.slash.fill", title: store.local.micOn ? Strings.Calls.microphone : Strings.Calls.muted, on: !store.local.micOn, named: !picture) { pressed { model.toggleMicrophone() } }
                    .frame(maxWidth: .infinity)
                CallButton(symbol: "phone.down.fill", title: Strings.Calls.end, tint: .red, named: !picture) { store.hangUp() }
                    .frame(maxWidth: .infinity)
            }
            // Over: the buttons fade where they stand, and the last line is what is left to read.
            .callShown(!store.phase.ended)
        }
    }

    private func pressed(_ action: () -> Void) { controls.touched(); action() }
}
