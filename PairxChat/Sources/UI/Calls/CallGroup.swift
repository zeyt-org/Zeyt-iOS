import SwiftUI

/// A video chat, a voice room, or a call people were added to: everyone in view, the one who speaks larger, my camera in a
/// corner as in a personal call, and the same bar and buttons.
struct GroupCallView: View {
    @ObservedObject var model: CallScreenModel
    @StateObject private var controls = CallControlsState()
    @State private var peopleShown = false
    @State private var keysShown = false
    @State private var leaving = false
    @State private var inviting: CallInviteModel?
    @State private var viewing: CallScreenRef?
    /// Whose screen is on the stage when several people show theirs; nobody chosen is the first who began.
    @State private var chosen: String?
    private var store: CallStore { model.store }
    private static let spacing: CGFloat = 8
    /// What the bar and the row of buttons take at the top and the bottom.
    private static let room = (top: CGFloat(56), bottom: CGFloat(100))

    /// The screen on the stage: the tiles move into a strip under it.
    private var presenter: CallParticipant? {
        let presenters = store.presenters
        return presenters.first { $0.id == chosen } ?? presenters.first
    }
    /// Everyone but me; in a call people were added to, also those it rings, as tiles that wait.
    private var others: [CallParticipant] { store.remotes + store.ringingTiles }
    /// The person a tap chose: large only with someone else to stand beside them.
    private var pinnedPerson: CallParticipant? {
        guard let id = model.pinned else { return nil }
        return ([store.local] + others).first { $0.id == id }
    }
    private var shown: Bool { controls.shown && !model.away }
    /// Captions stand over nobody: the people make room for them, for the panel's usual height at once so that they do not
    /// move with its first lines.
    private var captioned: CGFloat? {
        model.captionsHeight > 0 && model.captions.on ? Self.room.bottom + max(model.captionsHeight, 104) + 8 : nil
    }
    private var pictures: Bool { store.anyCamera || !store.presenters.isEmpty }
    private var watched: Bool {
        pictures && store.phase == .active && !store.remotes.isEmpty && !model.away && model.waiting == nil
            && !peopleShown && !keysShown && !leaving && inviting == nil && viewing == nil && model.adding == nil
    }

    var body: some View {
        GeometryReader { geometry in
            let whole = pinnedPerson == nil && presenter == nil && others.count == 1
            ZStack {
                Color.black.ignoresSafeArea().contentShape(Rectangle()).onTapGesture { controls.toggle() }
                if whole, let one = others.first {
                    // Two of us: as a personal call, the other fills the screen.
                    tile(one, whole: true).ignoresSafeArea()
                } else if others.isEmpty, pinnedPerson == nil, presenter == nil {
                    alone.ignoresSafeArea().contentShape(Rectangle()).onTapGesture { controls.toggle() }
                } else {
                    content
                        .padding(.top, shown ? Self.room.top : 0)
                        .padding(.bottom, captioned ?? (shown ? Self.room.bottom : 0))
                }
                VStack(spacing: 10) {
                    topBar.callShown(shown)
                    if store.local.screenOn && !store.phase.ended { CallSharingBar { store.toggleScreen() }.transition(.opacity).callShown(!model.away) }
                    VideoChatAppBar(model: model).callShown(shown)
                    notices.callShown(!model.away)
                    Spacer(minLength: 0)
                    CallCaptionsPlace(model: model)
                    buttons.callShown(shown)
                }
                .padding(.horizontal, 12)
                if cornerCamera { corner(geometry.size) }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $peopleShown) { CallParticipantsSheet(model: model) { peopleShown = false; invite() } }
        .sheet(isPresented: $keysShown) { CallKeysSheet(emoji: store.emoji, group: true, name: store.title) }
        .sheet(item: $model.adding) { CallAddSheet(model: model, people: $0) }
        .fullScreenCover(item: $viewing) { CallScreenViewer(model: model, id: $0.id) }
        .sheet(item: $inviting) { invites in
            CallInviteSheet(model: invites, avatar: { CallCenter.shared.avatarURL(of: $0) }, invite: { try await store.invite($0) }) { told in
                guard let told else { model.say(Strings.Calls.inviteFailed); return }
                model.say(told == 1 ? Strings.Calls.inviteSent : Strings.Calls.invitesSent)
            }
        }
        .confirmationDialog(Strings.Calls.leaveVideoChatQuestion, isPresented: $leaving, titleVisibility: .visible) {
            Button(Strings.Calls.leaveVideoChat) { store.hangUp() }
            if store.canManage { Button(Strings.Calls.endForAll, role: .destructive) { store.endForAll() } }
            Button(Strings.Common.cancel, role: .cancel) {}
        }
        .onAppear { controls.watch(watched) }
        .onChange(of: watched) { controls.watch($0) }
        .animation(.spring(response: 0.45, dampingFraction: 0.88), value: others.map(\.id))
        .animation(.spring(response: 0.45, dampingFraction: 0.88), value: model.spotlight)
        .animation(.spring(response: 0.45, dampingFraction: 0.88), value: model.pinned)
        .animation(.spring(response: 0.42, dampingFraction: 0.9), value: shown)
        .animation(.easeInOut(duration: 0.3), value: presenter?.id)
        .animation(.easeInOut(duration: 0.3), value: store.local.cameraOn)
        .animation(.easeInOut(duration: 0.3), value: store.local.screenOn)
        .animation(.easeInOut(duration: 0.3), value: model.notice)
        .animation(.spring(response: 0.42, dampingFraction: 0.9), value: model.captionsHeight)
    }

    // MARK: - People

    @ViewBuilder private var content: some View {
        if let person = pinnedPerson {
            focus(person)
        } else if let presenter {
            stage(presenter)
        } else {
            GeometryReader { geometry in
                // One lays itself out in place of the other: the two are never seen through each other.
                Group { if others.count <= CallTiles.most { grid(geometry.size) } else { crowd(geometry.size) } }
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            .padding(.horizontal, Self.spacing)
        }
    }

    /// Up to six, all in view. Each keeps their place; the one who speaks grows (CallTiles).
    private func grid(_ size: CGSize) -> some View {
        let people = others
        let frames = CallTiles.frames(people.count, in: size, spacing: Self.spacing, focus: people.firstIndex { $0.id == model.spotlight })
        return ZStack(alignment: .topLeading) {
            ForEach(Array(people.enumerated()), id: \.element.id) { place, person in
                let frame = frames[place]
                tile(person).frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// Seven and more: the one who speaks large, everyone else under them, scrolling.
    private func crowd(_ size: CGSize) -> some View {
        let people = others
        let first = people.first { $0.id == model.spotlight } ?? people.first
        let columns = size.width > size.height ? 5 : 3
        let width = (size.width - CGFloat(columns - 1) * Self.spacing) / CGFloat(columns)
        return VStack(spacing: Self.spacing) {
            if let first { tile(first).frame(height: size.height * 0.45) }
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: Self.spacing), count: columns), spacing: Self.spacing) {
                    ForEach(people.filter { $0.id != first?.id }) { tile($0, compact: true).frame(width: width, height: width * 4 / 3) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    /// Someone's screen large, whole, and everyone in a strip under it; a tap opens the screen to zoom and to turn. Other
    /// screens shown at the same time stand first in the strip: a tap brings one to the stage.
    private func stage(_ shown: CallParticipant) -> some View {
        VStack(spacing: Self.spacing) {
            CallStage(model: model, presenter: shown) { viewing = CallScreenRef(id: shown.id) }
                .padding(.horizontal, Self.spacing)
            strip(screens: store.presenters.filter { $0.id != shown.id }, people: [store.local] + others)
        }
    }

    /// One person large, chosen by a tap on their tile, and everyone else in a strip under them, shown screens first; a tap on
    /// the large tile brings everyone back, a tap in the strip brings another person or a screen up.
    private func focus(_ person: CallParticipant) -> some View {
        VStack(spacing: Self.spacing) {
            tile(person)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "pin.fill").font(.footnote.weight(.semibold)).foregroundStyle(.white)
                        .frame(width: 32, height: 32).callGlass(Circle()).padding(8).allowsHitTesting(false).accessibilityHidden(true)
                }
                .padding(.horizontal, Self.spacing)
            strip(screens: store.presenters, people: ([store.local] + others).filter { $0.id != person.id })
        }
    }

    private func strip(screens: [CallParticipant], people: [CallParticipant]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Self.spacing) {
                ForEach(screens) { other in
                    CallScreenThumb(model: model, presenter: other) { chosen = other.id; model.pinned = nil }.frame(width: 96, height: 128)
                }
                ForEach(people) { tile($0, compact: true).frame(width: 96, height: 128) }
            }
            .padding(.horizontal, Self.spacing)
        }
        .frame(height: 128)
    }

    /// Nobody else is here yet: my camera, or the calm backdrop with who the call is of.
    @ViewBuilder private var alone: some View {
        if store.local.cameraOn {
            CallVideo(model: model, participant: store.local)
        } else {
            CallBackdrop(name: store.shownTitle, avatarURL: store.avatarURL, id: store.colorID)
                .overlay(CallAvatar(name: store.shownTitle, avatarURL: store.avatarURL, size: 112, id: store.colorID))
        }
    }

    private var cornerCamera: Bool { store.local.cameraOn && !others.isEmpty && pinnedPerson == nil && presenter == nil && !store.phase.ended && !model.away }

    private func corner(_ size: CGSize) -> some View {
        let content = CGSize(width: 96, height: 138)
        return CallFloatingCorner(size: size, content: content, insets: model.cornerInsets(shown: Self.room, controls: shown), corner: model.corner ?? 3,
                                  moved: { model.corner = $0 }) {
            CallVideo(model: model, participant: store.local, compact: true)
                .frame(width: content.width, height: content.height)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18)))
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onTapGesture { if shown { pin(store.local.id) } else { controls.touched() } }
                .accessibilityLabel(Strings.Calls.yourCamera).accessibilityHint(Strings.Calls.pinPerson).accessibilityAddTraits(.isButton)
                .overlay(alignment: .bottomTrailing) { CallFlipButton(store: store).callShown(shown) }
        }
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    // MARK: - The bar, the words and the buttons

    private var topBar: some View {
        let flips = store.local.cameraOn && !cornerCamera && !store.phase.ended
        return CallTopBar(minimize: { model.onMinimize?() }, buttons: flips ? 2 : 1) {
            Button { peopleShown = true } label: { CallTitle(title: store.shownTitle, store: store, status: subtitle) }
                .buttonStyle(.plain).accessibilityHint(Strings.Calls.openMembers)
        } trailing: {
            if flips { CallFlipButton(store: store) }
            CallMenu(model: model, controls: controls, people: { peopleShown = true }) { keysShown = true }
        }
    }

    private func subtitle(at date: Date) -> String {
        // A call people were added to counts those in it, not those it still rings.
        let people = PairxChatController.members(store.everyone.count)
        return store.phase == .active ? "\(people) · \(CallText.duration(store.elapsed(at: date) ?? 0))" : store.status(at: date)
    }

    /// A word over the tiles or the stage: what a moderator took, a short notice, being alone.
    @ViewBuilder private var notices: some View {
        CallMutedTalkNote { pressed { model.toggleMicrophone() } }
        if store.local.deafened {
            // Nobody is heard: without a word the person would not know why.
            CallNote(symbol: "speaker.slash.fill", text: Strings.Calls.deafenedByModerator)
        } else if store.local.micLocked {
            CallNote(symbol: "mic.slash.fill", text: Strings.Calls.mutedByModerator)
        } else if let notice = model.notice {
            CallNote(text: notice).accessibilityAddTraits(.updatesFrequently)
        } else if store.remotes.isEmpty && store.phase == .active {
            if store.kind != .party { CallNote(text: Strings.Calls.alone) } else if store.ringing.isEmpty { CallNote(text: Strings.Calls.aloneParty) }
        }
    }

    /// «Пригласить»: the group's members who are not here.
    private func invite() {
        let store = store
        inviting = CallInviteModel(known: CallCenter.shared.knownMembers(of: store), load: { query in try await CallCenter.shared.groupMembers(of: store, query: query) },
                                   here: { Set(store.everyone.map(\.userID)) })
    }

    private var buttons: some View {
        let named = !pictures
        return CallButtonRow {
            CallSpeakerButton(store: store, controls: controls, named: named)
                .frame(maxWidth: .infinity)
            CallButton(symbol: store.local.cameraOn ? "video.fill" : "video.slash.fill", title: Strings.Calls.camera, on: store.local.cameraOn, named: named) { pressed { model.toggleCamera() } }
                .frame(maxWidth: .infinity)
            CallButton(symbol: store.local.micOn ? "mic.fill" : "mic.slash.fill", title: store.local.micOn ? Strings.Calls.microphone : Strings.Calls.muted, on: !store.local.micOn, named: named) { pressed { model.toggleMicrophone() } }
                .frame(maxWidth: .infinity)
            if store.isVoice {
                // A voice room has its chat: the room's links and pictures, as Discord's.
                CallButton(symbol: "bubble.left.and.bubble.right.fill", title: Strings.Space.chat, named: named) { CallCenter.shared.openVoiceChat() }
                    .frame(maxWidth: .infinity)
            } else if CallCenter.shared.invitesOffered(store) {
                // «Пригласить» instead of a raised hand: members of the group are called in.
                CallButton(symbol: "person.badge.plus", title: Strings.Calls.invite, named: named) { invite() }
                    .frame(maxWidth: .infinity)
            }
            CallButton(symbol: "phone.down.fill", title: Strings.Common.leave, tint: .red, named: named) { if store.canManage && !store.isVoice { leaving = true } else { store.hangUp() } }
                .frame(maxWidth: .infinity)
        }
        .callShown(!store.phase.ended)
    }

    private func pressed(_ action: () -> Void) { controls.touched(); action() }

    // MARK: - Tiles

    @ViewBuilder private func tile(_ person: CallParticipant, compact: Bool = false, whole: Bool = false) -> some View {
        if person.id.hasPrefix(CallRingingTile.prefix) { CallRingingTile(participant: person, compact: compact) } else { present(person, compact: compact, whole: whole) }
    }

    private func present(_ person: CallParticipant, compact: Bool, whole: Bool) -> some View {
        let pinned = model.pinned == person.id
        return CallTile(model: model, participant: person, compact: compact, whole: whole)
            // With only two here a tap is for the buttons; with more it makes the person large, and on the large one brings
            // everyone back. While the buttons are away the first tap only calls them.
            .onTapGesture { if whole { controls.toggle() } else if !shown { controls.touched() } else { pin(pinned ? nil : person.id) } }
            .accessibilityAction(named: pinned ? Strings.Calls.unpinPerson : Strings.Calls.pinPerson) { if !whole { pin(pinned ? nil : person.id) } }
            .contextMenu {
                // Someone without sound has no microphone either: «Вернуть звук» gives both back.
                if store.canManage && !person.isLocal && !person.deafened && person.micLocked {
                    Button { store.mute(person) } label: { Label(Strings.Calls.allowSpeak, systemImage: "mic") }
                } else if store.canManage && !person.isLocal && !person.deafened && person.micOn {
                    Button { store.mute(person) } label: { Label(Strings.Calls.micOffAction, systemImage: "mic.slash") }
                }
                if store.canManage && store.canDeafen && !person.isLocal {
                    Button { store.deafen(person) } label: {
                        Label(person.deafened ? Strings.Calls.undeafenAction : Strings.Calls.deafenAction,
                              systemImage: person.deafened ? "speaker.wave.2" : "speaker.slash")
                    }
                }
                if store.isVoice && store.canManage && !person.isLocal {
                    Button(role: .destructive) { store.kick(person) } label: { Label(Strings.Calls.removeFromRoom, systemImage: "person.fill.xmark") }
                }
            }
    }

    private func pin(_ id: String?) { controls.touched(); model.pinned = id }
}
