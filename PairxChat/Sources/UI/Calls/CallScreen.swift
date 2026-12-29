import AVFoundation
import SwiftUI
#if canImport(LiveKit)
import LiveKit
#endif

/// A second call ringing over this one (CallCenter.waiting): who calls, and whether with video.
struct CallWaiting: Equatable {
    let name: String
    let avatarURL: String?
    let id: String
    let video: Bool
}

/// CallStore speaks in callbacks (Core); SwiftUI watches this.
@MainActor final class CallScreenModel: ObservableObject {
    let store: CallStore
    let media: CallMedia
    lazy var captions = CallCaptionsModel(store: store, media: media)
    /// How high the captions stand over the buttons, or nothing: a camera thrown to a lower corner stands above them.
    @Published var captionsHeight: CGFloat = 0
    /// What the bar and the buttons, and the captions, take of a call's screen.
    func cornerInsets(shown: (top: CGFloat, bottom: CGFloat), controls: Bool) -> (top: CGFloat, bottom: CGFloat) {
        let bottom = controls ? shown.bottom : 8
        return (controls ? shown.top : 8, captionsHeight > 0 ? shown.bottom + captionsHeight + 8 : bottom)
    }
    var onMinimize: (() -> Void)?
    /// «Принять»: through CallKit in the app (CallSystem.answer), straight to the store in the demo.
    var onAccept: (() -> Void)?
    /// Another call rings over this one; «Завершить и ответить» and «Отклонить» on its strip.
    @Published var waiting: CallWaiting?
    var onWaitingAccept: (() -> Void)?
    var onWaitingDecline: (() -> Void)?
    /// The camera was refused: iOS asks only once, after that only Settings can allow it.
    @Published var cameraDenied = false
    /// The microphone was refused: the call goes on and the other side would hear nothing, so it is said, and the microphone shows off.
    @Published var microphoneDenied = false
    /// The microphone was allowed but would not start: the other side hears nothing, so it is said, with a way to try again.
    @Published var microphoneFailed = false
    /// A short word over the call («Приглашение отправлено»), gone after a moment.
    @Published var notice: String?
    /// «Добавить»: the people of my personal chats to call into this call (CallAdd.swift).
    @Published var adding: CallInviteModel?
    /// The sheet of «Добавить» is open over a personal call: its screen stays under the sheet until that closes, though the
    /// first person added has made the call a grid already — or the sheet would close and open again with the screen.
    @Published var addingOverPersonal = false
    private var noticeTask: Task<Void, Never>?
    func say(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }
    /// A tap on the corner of a personal call swapped the cameras: mine fills the call, the peer's stands in the corner.
    @Published var swapped = false
    /// The corner the cameras of a personal call were dragged to; until then the top right, or the bottom right under a shown screen.
    @Published var corner: Int?
    /// The call is folded: minimized into its small window, or out of the app in the system's picture in picture. Its
    /// screen then shows what the small window shows — no controls, my camera where the window has it — so that folding
    /// and unfolding only change the picture's size (CallMiniWindow.swift).
    @Published var away = false
    /// The size of the call's screen, for the small window to crop the same picture.
    var screenSize = UIScreen.main.bounds.size
    /// Whom a video chat shows large, chosen by a tap on their tile; nobody is the grid. The call's small window shows them too.
    @Published var pinned: String?
    /// Whom the small window of a video chat shows: the one who speaks, kept for a moment so that the picture does not jump
    /// with every word.
    @Published private(set) var spotlight: String?
    private var spotlightAt = Date.distantPast
    private var spotlightTask: Task<Void, Never>?
    private func followSpeaker() {
        guard store.isGroup else { return }
        if let pinned, !store.everyone.contains(where: { $0.id == pinned }) { self.pinned = nil }
        let remotes = store.remotes
        let here = spotlight.map { id in remotes.contains { $0.id == id } } ?? false
        guard let speaker = remotes.first(where: \.speaking)?.id, speaker != spotlight else {
            if !here, spotlight != nil { spotlight = nil }
            return
        }
        let wait = 2 - Date().timeIntervalSince(spotlightAt)
        if !here || wait <= 0 { spotlight = speaker; spotlightAt = Date(); return }
        guard spotlightTask == nil else { return }
        spotlightTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self else { return }
            self.spotlightTask = nil
            self.followSpeaker()
        }
    }
    /// The store found my microphone would not go on (LiveKitCallMedia.startMicrophone): said once.
    func storeChanged() {
        followSpeaker()
        if let problem = store.dualProblem { store.dualProblem = nil; say(problem.text) }
        guard let problem = store.microphoneProblem else { return }
        store.microphoneProblem = nil
        switch problem {
        case .denied: microphoneDenied = true
        case .failed: microphoneFailed = true
        }
    }
    /// «Принять»: the microphone is asked for first, if iOS has not asked yet; the call is answered either way.
    func accept() {
        guard !(media is DemoCallMedia), MicrophoneAccess.now == .undetermined else { answer(); return }
        MicrophoneAccess.request { granted in
            Task { @MainActor [weak self] in
                guard let self, !self.store.phase.ended else { return }
                if !granted { self.microphoneRefused() }
                self.answer()
            }
        }
    }
    private func answer() { if let onAccept { onAccept() } else { store.accept() } }
    /// «Микрофон»: a refused one does not turn on, Settings are offered instead.
    func toggleMicrophone() {
        if !store.local.micOn, !(media is DemoCallMedia), MicrophoneAccess.now == .denied { microphoneDenied = true; return }
        store.toggleMicrophone()
    }
    private func microphoneRefused() {
        if store.local.micOn { store.toggleMicrophone() }
        microphoneDenied = true
    }
    /// A call placed or joined asks for the microphone at once; an incoming one when it is answered.
    private func checkMicrophone() {
        guard !(media is DemoCallMedia), store.local.micOn else { return }
        switch MicrophoneAccess.now {
        case .denied: microphoneRefused()
        case .undetermined where store.phase != .incoming:
            MicrophoneAccess.request { granted in
                Task { @MainActor [weak self] in if !granted, let self, !self.store.phase.ended { self.microphoneRefused() } }
            }
        default: break
        }
    }
    /// «Видео»/«Камера»: the camera is asked for first, so a refused one never shows as on.
    func toggleCamera() {
        guard !store.local.cameraOn, !(media is DemoCallMedia) else { store.toggleCamera(); return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: store.toggleCamera()
        case .notDetermined:
            // Refused right here, nothing more is said: the person has just answered.
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor [weak self] in
                    guard let self, granted, !self.store.local.cameraOn, !self.store.phase.ended else { return }
                    self.store.toggleCamera()
                }
            }
        default: cameraDenied = true
        }
    }
    /// «Экран» is offered in a call that runs, where video is allowed and this phone can show its screen (the demo always can).
    var screenOffered: Bool {
        if store.local.screenOn { return true }
        guard store.phase == .active, store.mayShow else { return false }
        if media is DemoCallMedia { return true }
        #if canImport(LiveKit)
        return LiveKitCallMedia.canShowScreen
        #else
        return false
        #endif
    }
    init(store: CallStore, media: CallMedia) {
        self.store = store; self.media = media
        #if canImport(LiveKit)
        (media as? LiveKitCallMedia)?.onTracks = { [weak self] in self?.objectWillChange.send() }
        #endif
        checkMicrophone()
    }
}

/// Whether Pairx may record from the microphone.
enum MicrophoneAccess {
    case allowed, denied, undetermined

    static var now: MicrophoneAccess {
        if #available(iOS 17, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: return .allowed
            case .denied: return .denied
            default: return .undetermined
            }
        }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return .allowed
        case .denied: return .denied
        default: return .undetermined
        }
    }

    /// Asks once, if iOS has not asked yet; the app must be in front for the question to show.
    static func ask() async -> Bool {
        await withCheckedContinuation { continuation in request { continuation.resume(returning: $0) } }
    }

    static func request(_ done: @escaping @Sendable (Bool) -> Void) {
        if #available(iOS 17, *) { AVAudioApplication.requestRecordPermission(completionHandler: done) } else { AVAudioSession.sharedInstance().requestRecordPermission(done) }
    }
}

/// The call screen is always dark, whatever the app's theme.
struct CallScreen: View {
    @ObservedObject var model: CallScreenModel
    var body: some View {
        Group {
            // A call I am added to rings as a personal call does, with «Принять» and «Отклонить» on the screen (the system's
            // own call screen is not there in the simulator, nor always over an open app), and is the grid once answered.
            let rings = model.store.kind == .party && model.store.phase == .incoming
            if model.store.isGroup && !model.addingOverPersonal && !rings { GroupCallView(model: model) } else { DirectCallView(model: model) }
        }
        // Over, with only its last line left to read: a tap anywhere closes the screen, and one may call again at once. Where the
        // screen offers what to do next, its own buttons do. VoiceOver reads the line under it, and its own gesture closes too.
        .overlay {
            if model.store.phase.ended && !model.store.offersNext {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { CallCenter.shared.closeEnded() }
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAction(.escape) { CallCenter.shared.closeEnded() }
        .overlay(alignment: .top) {
            if let waiting = model.waiting, !model.away {
                CallWaitingStrip(waiting: waiting, accept: { model.onWaitingAccept?() }, decline: { model.onWaitingDecline?() })
                    .padding(.horizontal, 12).padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: model.waiting)
        .preferredColorScheme(.dark)
        .pairxTint()
        .callCaptions(model.captions)
        .alert(Strings.Calls.noCamera, isPresented: $model.cameraDenied) {
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Chat.openSettings) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
        } message: {
            Text(Strings.Calls.noCameraNote)
        }
        .alert(Strings.Chat.noMicrophone, isPresented: $model.microphoneDenied) {
            Button(Strings.Common.notNow, role: .cancel) {}
            Button(Strings.Chat.openSettings) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
        } message: {
            Text(Strings.Calls.noMicNote)
        }
        .alert(Strings.Calls.micFailed, isPresented: $model.microphoneFailed) {
            Button(Strings.Common.notNow, role: .cancel) {}
            Button(Strings.Calls.micRetry) { model.toggleMicrophone() }
        } message: {
            Text(Strings.Calls.cantHear)
        }
    }
}

// MARK: - The pictures of a personal call

// What a personal call shows, apart from its controls. The call's screen draws these, and the system's picture in picture
// draws the very same ones scaled down (CallMiniWindow.swift): leaving the app and coming back, the picture only changes
// its size. Video is drawn by a sample buffer layer, which goes on taking frames with the app in the background and fills
// its frame by the picture's own proportions.

extension CallScreenModel {
    var peerVideo: Bool { store.peer?.cameraOn == true && !store.phase.ended }
    /// The peer shows their screen: it takes the place of their camera, which moves to the corner beside mine.
    var peerScreen: Bool { store.peer?.screenOn == true && !store.phase.ended }
    /// The peer's picture fills the screen: their shown screen, else their camera.
    var staged: Bool { peerVideo || peerScreen }
    /// My camera fills the screen until the peer's arrives, as in FaceTime.
    var localFull: Bool { store.local.cameraOn && !staged && !store.phase.ended }
    /// Both cameras are on and no screen is shown: there is something to swap.
    var canSwap: Bool { peerVideo && store.local.cameraOn && !peerScreen }
    var swap: Bool { swapped && canSwap }
    /// The cameras in the corner: mine, and before it the peer's while their screen fills the call.
    var cornerCameras: [CallParticipant] {
        var people: [CallParticipant] = []
        if peerScreen, let peer = store.peer, peer.cameraOn { people.append(peer) }
        if store.local.cameraOn { people.append(swap ? store.peer ?? store.local : store.local) }
        return people
    }
}

/// What fills a personal call: the peer's shown screen, a camera, or the calm backdrop.
struct CallDirectBackground: View {
    @ObservedObject var model: CallScreenModel
    var body: some View {
        let store = model.store
        if model.peerScreen, let peer = store.peer {
            CallSharedScreen(model: model, participant: peer, layer: true).background(Color.black.ignoresSafeArea())
        } else if model.peerVideo, let peer = store.peer {
            CallVideo(model: model, participant: model.swap ? store.local : peer, layer: true)
        } else if model.localFull {
            CallVideo(model: model, participant: store.local, layer: true).overlay(Color.black.opacity(0.25))
        } else {
            CallBackdrop(name: store.title, avatarURL: store.avatarURL, id: store.colorID)
        }
    }
}

/// The cameras in a corner of a personal call, laid out in a space of `size` (the call's screen inside its safe area).
/// A drag moves them to the nearest corner and a tap swaps the cameras. While the call is folded (`away`) the camera
/// stands where the small window has it, so that the two are one picture.
struct CallDirectCorner: View {
    @ObservedObject var model: CallScreenModel
    let size: CGSize
    let insets: EdgeInsets
    /// The bar and the buttons are on the screen: the cameras keep clear of them, and take their room as they leave.
    let controls: Bool

    var body: some View {
        let people = model.cornerCameras
        // Two cameras stand side by side: a wide screen (a computer's) leaves room above and below it, not beside it.
        let each = people.count > 1 ? CGSize(width: 80, height: 112) : CGSize(width: 108, height: 156)
        let group = CGSize(width: each.width * CGFloat(people.count) + 8 * CGFloat(max(people.count - 1, 0)), height: each.height)
        // Folded: the place and the size the small window gives my camera, seen through the window's crop of this screen.
        let fold = CallMiniLayout.cornerOnScreen(model.screenSize)
        let folded = model.away && model.band && people.count == 1
            ? (place: CGPoint(x: fold.midX - insets.leading, y: fold.midY - insets.top), scale: fold.width / each.width) : nil
        CallFloatingCorner(size: size, content: group, insets: model.cornerInsets(shown: (60, 100), controls: controls), corner: model.corner ?? (model.peerScreen ? 3 : 1),
                           folded: folded, moved: { model.corner = $0 }) {
            HStack(spacing: 8) {
                ForEach(people) { person in
                    CallVideo(model: model, participant: person, compact: true, layer: true)
                        .frame(width: each.width, height: each.height)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18)))
                        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        // A tap swaps the corner's camera with the one that fills the call, as in FaceTime and WhatsApp.
                        .onTapGesture { if model.canSwap { withAnimation(.easeInOut(duration: 0.25)) { model.swapped.toggle() } } }
                        .accessibilityLabel(person.isLocal ? Strings.Calls.yourCamera : person.name)
                        .accessibilityHint(model.canSwap ? Strings.Calls.swapVideos : "")
                        .accessibilityAddTraits(model.canSwap ? .isButton : [])
                        .overlay(alignment: .bottomTrailing) { if person.isLocal { CallFlipButton(store: model.store).callShown(controls && !model.away) } }
                }
            }
            .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
        }
    }
}

/// One person in the video chat: camera or avatar, a name capsule, the speaker's ring.
struct CallTile: View {
    @ObservedObject var model: CallScreenModel
    let participant: CallParticipant
    /// In the strip under a shown screen: a smaller avatar, a smaller name.
    var compact = false
    /// Alone with me in the call: the tile is the screen, with no corners, and the name is in the bar.
    var whole = false
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if participant.cameraOn {
                CallVideo(model: model, participant: participant, compact: compact)
            } else {
                CallBackdrop(name: CallImages.face(participant), avatarURL: participant.avatarURL, blur: 40, id: participant.userID)
                    .overlay(CallAvatar(name: CallImages.face(participant), avatarURL: participant.avatarURL, size: whole ? 132 : compact ? 44 : 72, id: participant.userID)
                        .padding(.bottom, compact ? 22 : 0))
            }
            HStack(spacing: 6) {
                if participant.deafened { Image(systemName: "speaker.slash.fill").foregroundStyle(.red) }
                else if !participant.micOn { Image(systemName: "mic.slash.fill").foregroundStyle(.red) }
                Text(participant.isLocal ? Strings.Chat.you : participant.name).lineLimit(1)
                if participant.quality == .poor { Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange) }
            }
            .font((compact ? Font.caption2 : Font.footnote).weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, compact ? 7 : 10).padding(.vertical, compact ? 4 : 6)
            .callGlass(Capsule())
            .padding(compact ? 5 : 8)
            .opacity(whole ? 0 : 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: whole ? 0 : compact ? 16 : 22, style: .continuous))
        .overlay { if !whole { CallSpeakingRing(id: participant.id, speaking: participant.speaking, avatar: participant.cameraOn ? nil : compact ? 44 : 72, lift: compact ? 11 : 0, radius: compact ? 16 : 22) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(CallTile.label(participant))
    }
    static func label(_ p: CallParticipant) -> String {
        var parts = [p.isLocal ? Strings.Chat.you : p.name]
        if p.speaking { parts.append(Strings.Calls.speaking) }
        if p.deafened { parts.append(Strings.Calls.deafenedByModeratorLower) }
        else if !p.micOn { parts.append(Strings.Calls.micOffLower) }
        return parts.joined(separator: ", ")
    }
}

struct CallParticipantsSheet: View {
    @ObservedObject var model: CallScreenModel
    /// «Пригласить» at the top of a group's video chat, where the server takes invitations.
    var onInvite: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if let onInvite, CallCenter.shared.invitesOffered(model.store) {
                    Button(action: onInvite) {
                        Label(Strings.Calls.invite, systemImage: "person.badge.plus").foregroundStyle(Color(uiColor: .pairxAccent))
                    }
                }
                ForEach(model.store.everyone) { person in
                    HStack(spacing: 12) {
                        CallAvatar(name: CallImages.face(person), avatarURL: person.avatarURL, size: 40, id: person.userID)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.isLocal ? Strings.Chat.you : person.name).font(.body.weight(.medium))
                            Text(subtitle(person)).font(.footnote).foregroundStyle(person.speaking ? Color(uiColor: .pairxAccent) : .secondary)
                        }
                        Spacer()
                        Image(systemName: person.deafened ? "speaker.slash.fill" : person.micOn ? "mic.fill" : "mic.slash.fill")
                            .foregroundStyle(person.micOn && !person.deafened ? Color.secondary : Color.red)
                    }
                    .swipeActions {
                        if model.store.canManage && !person.isLocal && !person.deafened && person.micLocked {
                            Button { model.store.mute(person) } label: { Label(Strings.Calls.allowSpeak, systemImage: "mic") }.tint(.green)
                        } else if model.store.canManage && !person.isLocal && !person.deafened && person.micOn {
                            Button { model.store.mute(person) } label: { Label(Strings.Calls.micOffAction, systemImage: "mic.slash") }.tint(.orange)
                        }
                        if model.store.canManage && model.store.canDeafen && !person.isLocal {
                            if person.deafened {
                                Button { model.store.deafen(person) } label: { Label(Strings.Calls.undeafenAction, systemImage: "speaker.wave.2") }.tint(.green)
                            } else {
                                Button { model.store.deafen(person) } label: { Label(Strings.Calls.deafenAction, systemImage: "speaker.slash") }.tint(.red)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .navigationTitle(Strings.Calls.membersCount(model.store.everyone.count))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
    private func subtitle(_ person: CallParticipant) -> String {
        if person.speaking { return Strings.Calls.speaking }
        if person.deafened { return Strings.Calls.deafenedByModeratorLower }
        if person.micLocked { return Strings.Calls.mutedByModeratorLower }
        return person.micOn ? Strings.Calls.listening : Strings.Calls.micOffLower
    }
}

// MARK: - Joining a video chat

@MainActor final class VideoChatLobbyModel: ObservableObject {
    let title: String
    let photo: String?
    let participants: Int
    let starting: Bool
    let canStart: Bool
    /// Who is in the video chat already, with their ids for the avatars' colours.
    struct Face { let id: String; let person: CallPerson }
    @Published var faces: [Face] = []
    @Published var microphone = true
    @Published var camera = false
    var onJoin: ((Bool, Bool) -> Void)?
    var onCancel: (() -> Void)?
    /// The group, for its avatar colour.
    var id: String?
    /// A community's voice room: who is inside in words, what I may do there, and its chat.
    struct Voice {
        let status: String
        let names: String?
        let note: String?
        let canEnter: Bool
        let speak: Bool
        let video: Bool
        let onChat: () -> Void
    }
    @Published var voice: Voice?
    init(title: String, photo: String?, participants: Int, starting: Bool, canStart: Bool) {
        self.title = title; self.photo = photo; self.participants = participants; self.starting = starting; self.canStart = canStart
    }
}

struct VideoChatLobby: View {
    @ObservedObject var model: VideoChatLobbyModel
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CallRoundButton(symbol: "xmark", label: Strings.Common.close) { model.onCancel?() }
                Spacer()
            }
            .padding(.top, 8)
            Spacer()
            VStack(spacing: 14) {
                CallAvatar(name: model.title, avatarURL: model.photo, size: 104, id: model.id)
                Text(model.title).font(.title2.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
                Text(subtitle).font(.body).foregroundStyle(.white.opacity(0.7))
                if let names = model.voice?.names { Text(names).font(.subheadline).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center) }
                if !model.faces.isEmpty {
                    HStack(spacing: -10) {
                        ForEach(Array(model.faces.enumerated()), id: \.offset) { _, face in
                            CallAvatar(name: face.person.name, avatarURL: face.person.avatarURL, size: 36, id: face.id).overlay(Circle().strokeBorder(.black, lineWidth: 2))
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            Spacer()
            // The symbols sit in one column, so «Микрофон» and «Камера» start on one line whatever the symbol's width; the
            // switches take the brand blue of «Присоединиться».
            VStack(spacing: 0) {
                Toggle(isOn: $model.microphone) { lobbyLabel(Strings.Calls.microphone, model.microphone ? "mic.fill" : "mic.slash.fill") }
                    .padding(.horizontal, 18).frame(minHeight: 52).disabled(model.voice?.speak == false)
                if model.voice?.video != false {
                    Divider().padding(.leading, 18)
                    Toggle(isOn: $model.camera) { lobbyLabel(Strings.Calls.camera, model.camera ? "video.fill" : "video.slash.fill") }
                        .padding(.horizontal, 18).frame(minHeight: 52)
                }
            }
            .tint(.friendsAccentFill)
            .foregroundStyle(.white)
            .callGlass(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.bottom, 14)
            if let voice = model.voice {
                if let note = voice.note { Text(note).font(.footnote).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).padding(.bottom, 10) }
                Button { model.onJoin?(model.microphone && voice.speak, model.camera && voice.video) } label: {
                    Text(Strings.Calls.joinRoom).font(.headline).frame(maxWidth: .infinity).frame(minHeight: 34)
                }
                .callProminent()
                .disabled(!voice.canEnter)
                // The room's chat: links and pictures while it goes on, as Discord's.
                Button { voice.onChat() } label: { Label(Strings.Calls.openRoomChat, systemImage: "bubble.left.and.bubble.right").font(.subheadline.weight(.semibold)) }
                    .foregroundStyle(.white).padding(.top, 14)
            } else {
                Button { model.onJoin?(model.microphone, model.camera) } label: {
                    Text(model.starting ? Strings.Calls.startVideoChat : Strings.Calls.join).font(.headline).frame(maxWidth: .infinity).frame(minHeight: 34)
                }
                .callProminent()
                .disabled(model.starting && !model.canStart)
            }
            if model.voice == nil, model.starting && !model.canStart {
                Text(Strings.Calls.adminsStart).font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.top, 10)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .background(CallBackdrop(name: model.title, avatarURL: model.photo, id: model.id).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .pairxTint()
    }
    private func lobbyLabel(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 28)
            Text(title)
        }
    }
    private var subtitle: String {
        if let voice = model.voice { return voice.status }
        if model.starting { return Strings.Calls.notStarted }
        return model.participants > 0 ? Strings.Calls.inVideoChat(PairxChatController.members(model.participants)) : Strings.Calls.ongoing
    }
}

// MARK: - Pieces

/// How loud each person of the call is now (0…1), fed by the media room a dozen times a second; only the speaking
/// rings watch it, so the rest of the call screen is not redrawn as people talk.
@MainActor final class CallVoiceLevels: ObservableObject {
    static let shared = CallVoiceLevels()
    @Published private(set) var levels: [String: CGFloat] = [:]
    func update(_ next: [String: CGFloat]) {
        // Small changes are not worth a redraw.
        let changed = next.keys != levels.keys || next.contains { abs(($0.value) - (levels[$0.key] ?? 0)) > 0.03 }
        if changed { levels = next }
    }
}

/// The ring of the one who speaks: an accent border on the tile that swells and glows with the voice, and round an
/// avatar (camera off) two soft rings going out with it. Without a level (the demonstration) it breathes on its own.
struct CallSpeakingRing: View {
    let id: String
    let speaking: Bool
    /// The avatar's size where there is no camera, and how far above the middle it stands: its rings go round it.
    let avatar: CGFloat?
    var lift: CGFloat = 0
    var radius: CGFloat = 22
    @ObservedObject private var voice = CallVoiceLevels.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breath = false

    var body: some View {
        // Speech levels sit low: lifted so ordinary talk fills most of the range.
        let level = speaking && !reduceMotion ? min(1, max(voice.levels[id] ?? 0, 0) * 2.2) : 0
        let swell = speaking ? 0.35 + 0.65 * max(level, breath ? 0.35 : 0.1) : 0
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.strokeBorder(Color(uiColor: .pairxAccent), lineWidth: speaking ? 2 + 2 * swell : 0)
            // The glow inside the border, deeper as the voice is louder.
            shape.strokeBorder(Color(uiColor: .pairxAccent).opacity(0.45 * swell), lineWidth: 10 * swell).blur(radius: 8)
                .clipShape(shape)
            if let avatar {
                ForEach(0..<2, id: \.self) { k in
                    Circle().strokeBorder(Color.white.opacity((k == 0 ? 0.5 : 0.28) * swell), lineWidth: 2)
                        .frame(width: avatar, height: avatar)
                        .scaleEffect(1 + (k == 0 ? 0.16 : 0.34) * swell)
                        .offset(y: -lift)
                }
            }
        }
        .animation(.easeOut(duration: 0.14), value: level)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: speaking)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { startBreathing() }
        .onChange(of: speaking) { _ in startBreathing() }
    }

    private func startBreathing() {
        guard speaking, !reduceMotion else { breath = false; return }
        withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { breath = true }
    }
}

extension View {
    /// The symbols' own change where the system has it: the shapes morph (iOS 18) or roll in by layer (iOS 17).
    @ViewBuilder func callSymbolTransition<V: Equatable>(value: V) -> some View {
        if #available(iOS 18.0, *) {
            contentTransition(.symbolEffect(.replace.magic(fallback: .replace.downUp.byLayer))).animation(.default, value: value)
        } else if #available(iOS 17.0, *) {
            contentTransition(.symbolEffect(.replace.downUp.byLayer)).animation(.default, value: value)
        } else {
            self
        }
    }
}

struct CallKeysSheet: View {
    let emoji: [String]
    let group: Bool
    let name: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            Text(emoji.joined(separator: " ")).font(.system(size: 48)).padding(.top, 28)
            Text(Strings.Calls.e2ee).font(.title3.weight(.semibold))
            Text(group
                 ? Strings.Calls.e2eeGroup
                 : Strings.Calls.e2eeCall(name))
                .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
            Button(Strings.Common.ok) { dismiss() }.callProminent().padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        // Large text does not fit 360 pt: the sheet can grow.
        .presentationDetents([.height(360), .large])
        .preferredColorScheme(.dark)
    }
}

/// Soft waves going out of the avatar while the call rings or connects; once it is answered they draw back into it
/// and the avatar nods.
struct CallWaves: View {
    let phase: CallPhase
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var nod = false

    private var calling: Bool { [.outgoing, .incoming, .connecting, .reconnecting].contains(phase) }

    var body: some View {
        CallWaveRings(size: size, running: calling && !reduceMotion, reach: phase == .incoming ? 1.05 : 0.85)
            .frame(width: size, height: size)
            .opacity(calling ? 1 : 0)
            .scaleEffect(calling ? 1 : 0.92)
            .animation(.easeIn(duration: 0.28), value: calling)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay(Circle().fill(Color.white.opacity(nod ? 0.18 : 0)).frame(width: size, height: size).scaleEffect(nod ? 1.08 : 1))
            .onChange(of: phase) { next in
                guard next == .active, !reduceMotion else { return }
                withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) { nod = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { withAnimation(.easeOut(duration: 0.4)) { nod = false } }
            }
    }
}

/// The waves themselves: one ring animated by Core Animation and repeated three times a third of a period apart, so a
/// ringing call does not redraw the screen every frame. Standing still, one ring a quarter of the way out shows.
private struct CallWaveRings: UIViewRepresentable {
    let size: CGFloat
    let running: Bool
    let reach: CGFloat

    final class Rings: UIView {
        private let replicator = CAReplicatorLayer()
        private let ring = CAShapeLayer()
        private var shown: (running: Bool, reach: CGFloat)?
        /// Seconds for one wave to go out.
        private static let period: CFTimeInterval = 2.4

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            ring.fillColor = UIColor.white.withAlphaComponent(0.10).cgColor
            ring.strokeColor = UIColor.white.withAlphaComponent(0.32).cgColor
            ring.lineWidth = 1.5
            replicator.addSublayer(ring)
            replicator.instanceCount = 3
            replicator.instanceDelay = Self.period / 3
            layer.addSublayer(replicator)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            replicator.frame = bounds
            ring.frame = bounds
            ring.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75)).cgPath
        }

        func show(running: Bool, reach: CGFloat) {
            if let shown, shown.running == running, shown.reach == reach { return }
            shown = (running, reach)
            ring.removeAllAnimations()
            guard running else {
                replicator.instanceCount = 1
                ring.transform = CATransform3DMakeScale(1 + 0.25 * reach, 1 + 0.25 * reach, 1)
                ring.opacity = 0.75
                return
            }
            replicator.instanceCount = 3
            ring.transform = CATransform3DIdentity
            ring.opacity = 0
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 1; grow.toValue = 1 + reach
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0
            let wave = CAAnimationGroup()
            wave.animations = [grow, fade]
            wave.duration = Self.period
            wave.repeatCount = .infinity
            wave.isRemovedOnCompletion = false
            ring.add(wave, forKey: "wave")
        }
    }

    func makeUIView(context: Context) -> Rings { Rings() }
    func updateUIView(_ view: Rings, context: Context) { view.show(running: running, reach: reach) }
}

/// A second call ringing over the call, as other apps with calls show it: who calls, and the two ways to take it — decline,
/// or end this call and answer. On glass over the top of the call's screen, above its own bar.
struct CallWaitingStrip: View {
    let waiting: CallWaiting
    let accept: () -> Void
    let decline: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        // Large text: the two buttons stand one under the other, each with its whole words.
        let tall = textSize.isAccessibilitySize
        let buttons = tall ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                CallAvatar(name: waiting.name, avatarURL: waiting.avatarURL, size: 44, id: waiting.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(waiting.name).font(.headline).foregroundStyle(.white).lineLimit(1)
                    Text(waiting.video ? Strings.Calls.incomingVideoCall : Strings.Calls.incomingCall)
                        .font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            buttons {
                // «Отклонить» as wide as its words; the rest is «Завершить и ответить», which needs the room.
                Button(action: decline) {
                    Label(Strings.Calls.waitingDecline, systemImage: "phone.down.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, 18)
                        .frame(maxWidth: tall ? .infinity : nil, minHeight: 44)
                        .background(Color(red: 0.95, green: 0.25, blue: 0.26), in: Capsule())
                }
                .fixedSize(horizontal: !tall, vertical: false)
                Button(action: accept) {
                    Label(Strings.Calls.waitingEndAndAnswer, systemImage: waiting.video ? "video.fill" : "phone.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color(red: 0.2, green: 0.74, blue: 0.4), in: Capsule())
                }
                .accessibilityHint(Strings.Calls.waitingNote)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .callGlass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
    }
}

struct CallAvatar: View {
    let name: String
    let avatarURL: String?
    var size: CGFloat
    var id: String? = nil
    var body: some View {
        Group {
            if let image = CallImages.image(avatarURL) { Image(uiImage: image).resizable().scaledToFill() }
            else {
                let tone = UIAvatarView.tone(forSeed: UIAvatarView.colorSeed(id: id, name: name))
                Text(UIAvatarView.initials(from: name)).font(.system(size: size * 0.38, weight: .semibold, design: .rounded)).foregroundStyle(Color(uiColor: tone.ink))
                    .frame(width: size, height: size)
                    .background(Color(uiColor: tone.fill))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// The calm background behind a call without video: the photo blurred, or the person's colours.
struct CallBackdrop: View {
    let name: String
    let avatarURL: String?
    var blur: CGFloat = 60
    var id: String? = nil
    var body: some View {
        ZStack {
            LinearGradient(colors: CallImages.colors(name, id: id).map { $0.opacity(0.85) } + [.black], startPoint: .topLeading, endPoint: .bottom)
            // Filled in an overlay: a bare scaledToFill photo would widen the ZStack past the screen
            // and push the call's name and buttons off to the side.
            if let image = CallImages.image(avatarURL) {
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill().blur(radius: blur).opacity(0.7) }
            }
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
        }
        .clipped()
    }
}

/// A participant's camera, or in the demo a live-looking stand-in.
struct CallVideo: View {
    @ObservedObject var model: CallScreenModel
    let participant: CallParticipant
    /// A small tile (the strip under a shown screen, the corner): the demo's stand-in draws a smaller avatar.
    var compact = false
    /// In the system's picture in picture: drawn by a sample buffer layer, which the system shows with the app in the background.
    var layer = false
    /// My own camera: over it, both cameras as they are sent, while both are on. The plain picture stays underneath.
    var body: some View { picture.overlay { if participant.isLocal { CallDualSelf(model: model, compact: compact) } } }
    @ViewBuilder private var picture: some View {
        #if canImport(LiveKit)
        if let media = model.media as? LiveKitCallMedia, let track = media.track(for: participant.isLocal ? model.store.local.id : participant.id) {
            SwiftUIVideoView(track, layoutMode: .fill, mirrorMode: .auto, renderMode: layer ? .sampleBuffer : .auto)
        } else {
            DemoVideo(participant: participant, compact: compact)
        }
        #else
        DemoVideo(participant: participant, compact: compact)
        #endif
    }
}

/// The demo has no cameras: slowly moving colours behind the person stand in for a picture.
struct DemoVideo: View {
    let participant: CallParticipant
    var compact = false
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let colors = CallImages.colors(CallImages.face(participant), id: participant.userID)
            ZStack {
                Color.black
                RadialGradient(colors: [colors[0], .clear], center: UnitPoint(x: 0.5 + 0.3 * cos(t / 3), y: 0.4 + 0.2 * sin(t / 4)), startRadius: 10, endRadius: 420)
                RadialGradient(colors: [colors[1].opacity(0.9), .clear], center: UnitPoint(x: 0.5 + 0.3 * sin(t / 5), y: 0.7 + 0.15 * cos(t / 3)), startRadius: 10, endRadius: 380)
                CallAvatar(name: CallImages.face(participant), avatarURL: participant.avatarURL, size: compact ? 44 : 88, id: participant.userID)
                    .scaleEffect(1 + 0.02 * sin(t * 2))
            }
        }
        .clipped()
    }
}

enum CallImages {
    /// The name a participant's avatar is drawn from: one's own is the account's name, as in the profile («А», not
    /// the «В» of the «Вы» the tile is labelled with).
    @MainActor static func face(_ participant: CallParticipant) -> String {
        guard participant.isLocal, let own = ChatRuntime.shared.session?.config.name, !own.isEmpty else { return participant.name }
        return own
    }
    /// Decoded once per address: the tiles redraw with every speaker and track change.
    private static let cache = NSCache<NSString, UIImage>()
    static func image(_ url: String?) -> UIImage? {
        guard let url else { return nil }
        if let cached = cache.object(forKey: url as NSString) { return cached }
        var image: UIImage?
        if url.hasPrefix("data:image/"), let encoded = url.split(separator: ",", maxSplits: 1).last, let data = Data(base64Encoded: String(encoded)) { image = UIImage(data: data) }
        else if let file = URL(string: url), file.isFileURL { image = UIImage(contentsOfFile: file.path) }
        if let image { cache.setObject(image, forKey: url as NSString) }
        return image
    }
    /// The person's or group's avatar colours, as in the chat (UIAvatarView's palette): by id, or by name without one.
    @MainActor static func colors(_ name: String, id: String? = nil) -> [Color] {
        let pair = UIAvatarView.paletteGradient(forSeed: UIAvatarView.colorSeed(id: id, name: name))
        return [Color(uiColor: pair.top), Color(uiColor: pair.bottom)]
    }
}

extension CallStore {
    /// Whose colour the call wears: the group's, or the person called — known from the first ring, before they are in the
    /// room, so the colour does not change with the answer.
    var colorID: String? { kind == .direct || kind == .party ? peerID ?? peer?.userID : conversationID }
}

extension View {
    /// Liquid Glass on iOS 26, thin material before; `tint` colours the glass (end call, accept).
    @ViewBuilder func callGlass<S: Shape>(_ shape: S, tint: Color? = nil, enabled: Bool = true) -> some View {
        if !enabled { self }
        else if #available(iOS 26.0, *) { glassEffect(tint.map { Glass.regular.tint($0).interactive() } ?? Glass.regular.interactive(), in: shape) }
        else if let tint { background(tint, in: shape) }
        else { background(.ultraThinMaterial, in: shape) }
    }

    /// The main action of a call screen: the app's prominent glass button.
    func callProminent() -> some View { appButton(prominent: true) }
}
