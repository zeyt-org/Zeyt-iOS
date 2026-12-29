import SwiftUI
import UIKit

extension Notification.Name {
    /// Posted whenever active Watch Together room status or membership changes, so open chat headers refresh `ChatWatchBar`.
    static let pairxWatchStatusChanged = Notification.Name("pairxWatchStatusChanged")
}

/// The room: who is in it, what can be done there, and the way out, always in sight at the bottom.
struct BrowserWatchRoomSheet: View {
    @ObservedObject var runtime: BrowserRuntime
    let close: () -> Void

    private var watch: WatchRoomStore { runtime.watch }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if watch.phase.isActive, let room = watch.room {
                        if watch.phase != .connected { status }
                        people(room)
                        actions(room)
                        if watch.isHost { everyoneToggle(room) }
                    } else if watch.phase.isActive {
                        ProgressView().padding(.top, 40).accessibilityHidden(true)
                        status
                    } else {
                        ended
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if watch.phase.isActive {
                    BrowserWatchExitButton(runtime: runtime) {
                        Text(Strings.Browser.watchExit).frame(maxWidth: .infinity)
                    }
                    .appButton()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .appBackground))
                }
            }
            .background(Color(uiColor: .appBackground).ignoresSafeArea())
            .navigationTitle(Strings.Browser.watchRoomTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { close() } label: {
                        Image(systemName: "xmark")
                    }
                    .tint(.primary)
                    .accessibilityLabel(Strings.Common.close)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .pairxTint()
    }

    /// Only while something is wrong or not ready: otherwise the people below say it all.
    private var status: some View {
        Text(runtime.watchHeadline)
            .font(.subheadline)
            .foregroundStyle(Color(uiColor: .pairxMuted))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private var ended: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2")
                .font(.largeTitle)
                .foregroundStyle(Color(uiColor: .pairxMuted))
                .accessibilityHidden(true)
            Text(Strings.Browser.watchClosedNotice)
                .font(.subheadline)
                .foregroundStyle(Color(uiColor: .pairxMuted))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func people(_ room: WatchRoomSnapshot) -> some View {
        ProfileGroup(Strings.Browser.watchParticipants) {
            ForEach(Array(room.participants.enumerated()), id: \.element.id) { index, person in
                if index > 0 { ProfileDivider(inset: 64) }
                participantRow(
                    person,
                    isHost: person.userID == room.hostID,
                    canPromote: watch.isHost && person.userID != watch.myUserID && !person.reconnecting
                )
            }
        }
    }

    private func actions(_ room: WatchRoomSnapshot) -> some View {
        ProfileGroup {
            ProfileRow(icon: "paperplane", tint: Color(uiColor: .pairxAccent), title: Strings.Browser.watchInviteChat, chevron: false, plain: true, wraps: true) {
                runtime.sendWatchInviteToRoomChat()
                close()
            }
            if let callAction = watchCallAction(for: room) {
                ProfileDivider()
                ProfileRow(icon: callAction.icon, tint: Color(uiColor: .pairxAccent), title: callAction.title, chevron: false, plain: true, wraps: true) {
                    close()
                    callAction.run()
                }
            }
            // The film on another tab is not the room's.
            if runtime.roomPlace == .here, runtime.activeTabHasVideo {
                ProfileDivider()
                ProfileRow(
                    icon: runtime.isVideoMuted ? "speaker.wave.2" : "speaker.slash",
                    tint: Color(uiColor: .pairxAccent),
                    title: runtime.isVideoMuted ? Strings.Browser.watchUnmuteVideo : Strings.Browser.watchMuteVideo,
                    chevron: false,
                    plain: true,
                    wraps: true
                ) {
                    runtime.toggleActiveVideoMute()
                }
                ProfileDivider()
                ProfileRow(icon: "pip.enter", tint: Color(uiColor: .pairxAccent), title: Strings.Browser.watchPip, chevron: false, plain: true, wraps: true) {
                    close()
                    runtime.requestPictureInPicture()
                }
            }
        }
    }

    private func everyoneToggle(_ room: WatchRoomSnapshot) -> some View {
        ProfileGroup(footer: Strings.Browser.watchEveryoneNavigateNote) {
            ProfileCell {
                Toggle(isOn: Binding(
                    get: { room.controlMode == .everyone },
                    set: { watch.setControlMode($0 ? .everyone : .hostOnly) }
                )) {
                    Text(Strings.Browser.watchEveryoneNavigate)
                        .font(.body)
                        .foregroundStyle(Color(uiColor: .pairxText))
                }
            }
        }
    }

    private func participantRow(_ person: WatchParticipant, isHost: Bool, canPromote: Bool) -> some View {
        // Beside a large name the button has no room: it goes under it.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                personLabel(person, isHost: isHost)
                Spacer(minLength: 8)
                if canPromote { promoteButton(person) }
            }
            VStack(alignment: .leading, spacing: 0) {
                personLabel(person, isHost: isHost)
                if canPromote { promoteButton(person).padding(.leading, 48) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
    }

    private func personLabel(_ person: WatchParticipant, isHost: Bool) -> some View {
        let name = person.userID == watch.myUserID ? Strings.Browser.watchYou : person.name
        let trouble = person.reconnecting ? Strings.Browser.watchReconnecting : person.buffering ? Strings.Browser.watchBufferingOne(name) : nil
        return HStack(spacing: 12) {
            ChatAvatar(url: nil, name: person.name, seed: UIAvatarView.colorSeed(id: person.userID, name: person.name), size: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body)
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .lineLimit(1)
                if isHost {
                    Text(Strings.Browser.watchHostBadge)
                        .font(.caption)
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                }
                if let trouble {
                    Text(trouble)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func promoteButton(_ person: WatchParticipant) -> some View {
        Button {
            watch.transferHost(to: person.userID)
        } label: {
            Text(Strings.Browser.watchMakeHost)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(Color(uiColor: .pairxAccent))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(uiColor: .pairxText).opacity(0.08), in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(Strings.Browser.watchMakeHost), \(person.name)")
    }

    private struct CallAction {
        let icon: String
        let title: String
        let run: () -> Void
    }

    private func watchCallAction(for room: WatchRoomSnapshot) -> CallAction? {
        if let call = CallCenter.shared.store, !call.phase.ended {
            return CallAction(icon: "phone.fill", title: Strings.Browser.watchReturnCall) {
                CallCenter.shared.expand()
            }
        }
        guard let session = ChatRuntime.shared.session,
              let target = session.store.conversations.first(where: { $0.id == room.conversationID }),
              !target.is_saved, !target.blocked
        else { return nil }
        return CallAction(icon: "phone.fill", title: Strings.Browser.watchStartCall) {
            if target.isGroup {
                CallCenter.shared.openVideoChat(target, photo: session.groupPhotoURL(target))
            } else {
                CallCenter.shared.call(target, video: false)
            }
        }
    }
}
