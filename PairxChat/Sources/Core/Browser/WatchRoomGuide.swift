import Foundation

/// The one sentence that tells a person what is going on in a Watch Together room, the same in every place that shows it.
/// It names a trouble (connection, loading) only while there is one, and otherwise who is here.
public enum WatchRoomHeadline {
    /// `others`: names of the people in the room besides this person. `waitingFor`: the other person's name in a
    /// one-to-one chat, `nil` in a group.
    public static func text(
        phase: WatchRoomPhase, hasPage: Bool, canChoosePage: Bool, hostName: String,
        others: [String], waitingFor: String?, bufferingNames: [String], pageLoading: Bool
    ) -> String {
        guard phase == .connected else {
            return BrowserWatchStatusText.text(phase: phase, bufferingNames: [], pageLoading: false)
        }
        if !hasPage {
            return canChoosePage || hostName.isEmpty ? Strings.Browser.watchChoosePage : Strings.Browser.watchHostChoosing(hostName)
        }
        if pageLoading || !bufferingNames.isEmpty {
            return BrowserWatchStatusText.text(phase: phase, bufferingNames: bufferingNames, pageLoading: pageLoading)
        }
        switch others.count {
        case 0:
            guard let waitingFor, !waitingFor.isEmpty else { return Strings.Browser.watchWaitingGroup }
            return Strings.Browser.watchWaitingOne(waitingFor)
        case 1 where !others[0].isEmpty: return Strings.Browser.watchWithOne(others[0])
        default: return Strings.Browser.watchWithMany(others.count + 1)
        }
    }
}

extension WatchRoomStore {
    /// The people in the room besides this person, those who are coming back after a lost connection included.
    public var others: [WatchParticipant] { room?.participants.filter { $0.userID != myUserID } ?? [] }

    /// Leaving takes one tap, except for a host with others in the room: they choose between leaving and ending it.
    public var exitNeedsChoice: Bool { phase == .connected && isHost && !others.isEmpty }
}
