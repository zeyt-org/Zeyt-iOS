import Foundation

/// Calls as in: a personal call rings the peer; a group video chat is a room members join, and a community's voice
/// room one that nobody starts. `party` is a personal call people were added to: the
/// same call and room, now of its own list of people.
public enum CallKind: String, Codable, Equatable, Sendable { case direct, group, voice, party }

public enum CallEndReason: String, Codable, Equatable, Sendable {
    case hangup, declined, missed, busy, failed, unavailable
    case endedByAdmin = "ended_by_admin"
    case answeredElsewhere = "answered_elsewhere"
}

/// The server's view of a call: `call` in replies and in `{"type":"call"}` frames.
public struct CallInfo: Codable, Equatable, Sendable {
    public var id: String
    public var conversation_id: String
    public var kind: CallKind
    public var video: Bool
    /// `ringing`, `active` or `ended`.
    public var state: String
    public var created_by: String
    public var end_reason: CallEndReason?
    public var participants: Int?
    /// Seconds since 1970 when the call was answered or the video chat started.
    public var started_at: Double?
    /// Seconds since 1970 when it ended.
    public var ended_at: Double?
    /// What a group's video chat opened together.
    public var app: CallApp?
    /// A voice room: the first of those in it, by the community's names, and its community.
    public var people: [VoicePerson]?
    public var space_id: String?
    /// A call people were added to (`party`): `people` are those in it, `ringing` those it rings now, and `mine` how I stand
    /// in it — `ringing`, `joined`, `lost`, or out of it (`declined`, `missed`, `busy`, `left`).
    public var ringing: [VoicePerson]?
    public var mine: String?
    /// `call_get` of such a call: everyone else who ever was called into it — whom to call again once it is over.
    public var everyone: [VoicePerson]?

    public init(id: String, conversation_id: String, kind: CallKind, video: Bool, state: String, created_by: String,
                end_reason: CallEndReason? = nil, participants: Int? = nil, started_at: Double? = nil, ended_at: Double? = nil) {
        self.id = id; self.conversation_id = conversation_id; self.kind = kind; self.video = video; self.state = state
        self.created_by = created_by; self.end_reason = end_reason; self.participants = participants; self.started_at = started_at
        self.ended_at = ended_at
    }
    public var ended: Bool { state == "ended" }
    /// A voice room's state, for its community's page; nil when nobody is in it.
    public var voice: VoiceState? {
        guard let count = participants, count > 0, !ended else { return nil }
        return VoiceState(id: id, participants: count, people: people ?? [])
    }
}

/// A video chat's app: the group's message that carries it (its instance is everyone's in the video chat), the app and its
/// name, who started it — empty once their account is gone — and when.
public struct CallApp: Codable, Equatable, Sendable {
    public var message_id: String
    public var app_id: String
    public var name: String
    public var started_by: String
    /// Seconds since 1970.
    public var started_at: Double?
    public init(message_id: String, app_id: String, name: String, started_by: String, started_at: Double? = nil) {
        self.message_id = message_id; self.app_id = app_id; self.name = name; self.started_by = started_by; self.started_at = started_at
    }
}

/// `call_join`: where and with what the device joins the media room.
public struct CallJoin: Codable, Equatable, Sendable {
    public var url: String
    public var token: String
    /// This device's identity in the room, `user:session`.
    public var identity: String
    /// Cloudflare TURN for this join: used only when the app reaches the server through Cloudflare (ServerRoute), that is
    /// behind a VPN abroad, where the media server may be out of reach directly. Absent from servers without a TURN key.
    public var ice_servers: [CallRelay]?
    /// To a device that said `call_mls`: the call's MLS group.
    public var mls: CallMlsJoin?
    public init(url: String, token: String, identity: String, ice_servers: [CallRelay]? = nil, mls: CallMlsJoin? = nil) {
        self.url = url; self.token = token; self.identity = identity; self.ice_servers = ice_servers; self.mls = mls
    }
}

/// One TURN relay with its short-lived credentials (`IceServer` in calls.proto).
public struct CallRelay: Codable, Equatable, Sendable {
    public var urls: [String]
    public var username: String
    public var credential: String
    public init(urls: [String], username: String, credential: String) { self.urls = urls; self.username = username; self.credential = credential }
}

/// `{"type":"call","event":…,"call":{…}}`: `incoming`, `accepted`, `updated`, `ended`.
public struct CallFrame: Equatable, Sendable {
    public var event: String
    public var call: CallInfo
    /// The session that answered, for `accepted`: other devices of the same person stop ringing.
    public var session: String?
    /// `moved`: the voice room a moderator sends me to.
    public var to: String?
    /// `invited`: who calls me into a group's video chat, and their name as I may see it.
    /// `incoming` of a call people were added to: who added me.
    public var from: String?
    public var fromName: String?
    /// `dismissed`: why I am no longer in a call people were added to (`declined`, `missed`, `busy`, `left`).
    public var reason: String?
    public init(event: String, call: CallInfo, session: String? = nil, to: String? = nil, from: String? = nil, fromName: String? = nil, reason: String? = nil) {
        self.event = event; self.call = call; self.session = session; self.to = to; self.from = from; self.fromName = fromName; self.reason = reason
    }
}

/// `call_add`: the call as it stands now, whom it rings, and who could not be called and why — `busy`, `unavailable` (their
/// privacy or a block), `old_app` (no device of theirs takes such calls), `full`.
public struct CallAdded: Codable, Equatable, Sendable {
    public struct Refusal: Codable, Equatable, Sendable {
        public var user_id: String
        public var reason: String
        public init(user_id: String, reason: String) { self.user_id = user_id; self.reason = reason }
    }
    /// Absent from `call_group` when nobody could be rung: no call came of it.
    public var call: CallInfo?
    public var added: [String]?
    public var refused: [Refusal]?
    public init(call: CallInfo?, added: [String] = [], refused: [Refusal] = []) { self.call = call; self.added = added; self.refused = refused }
}

/// A call people were added to, as the calls tab lists it: everyone else who
/// was called into it, whether it still goes on, how I stand in it, and my other records of it that this one stands for.
public struct CallParty: Codable, Equatable, Sendable {
    public var call_id: String
    public var people: [VoicePerson]
    public var running: Bool?
    public var mine: String?
    public var records: [String]?
    public init(call_id: String, people: [VoicePerson], running: Bool = false, mine: String? = nil, records: [String] = []) {
        self.call_id = call_id; self.people = people; self.running = running; self.mine = mine; self.records = records
    }
    /// The call's people in a line, as its row and its screen name it.
    public var names: String { people.map(\.name).joined(separator: ", ") }
}

public enum CallQuality: String, Equatable, Sendable { case good, poor, lost }

/// Someone in the media room, as the call screen shows them.
public struct CallParticipant: Equatable, Sendable, Identifiable {
    /// Media identity, `user:session`.
    public var id: String
    public var userID: String
    public var name: String
    public var avatarURL: String?
    public var isLocal: Bool
    public var micOn: Bool
    public var cameraOn: Bool
    /// They show their screen to the call: a picture apart from the camera, both may be on at once.
    public var screenOn: Bool
    public var speaking: Bool
    public var quality: CallQuality
    /// A moderator turned the microphone off: it stays off until a moderator gives it back.
    public var micLocked: Bool
    /// A moderator took their sound («Отключить звук», as Discord's server deafen): they hear nobody and say nothing until a
    /// moderator gives it back.
    public var deafened: Bool
    public init(id: String, userID: String, name: String, avatarURL: String? = nil, isLocal: Bool = false, micOn: Bool = true,
                cameraOn: Bool = false, speaking: Bool = false, quality: CallQuality = .good, micLocked: Bool = false, deafened: Bool = false,
                screenOn: Bool = false) {
        self.id = id; self.userID = userID; self.name = name; self.avatarURL = avatarURL; self.isLocal = isLocal; self.micOn = micOn
        self.cameraOn = cameraOn; self.speaking = speaking; self.quality = quality; self.micLocked = micLocked; self.deafened = deafened
        self.screenOn = screenOn
    }
    /// `user:session` → `user`.
    public static func user(of identity: String) -> String {
        String(identity.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(identity))
    }
}

/// A person the call names: the host resolves chat user IDs with the hidden-name rule it already applies.
public struct CallPerson: Equatable, Sendable {
    public var name: String
    public var avatarURL: String?
    public init(name: String, avatarURL: String? = nil) { self.name = name; self.avatarURL = avatarURL }
}

public enum CallPhase: Equatable, Sendable {
    /// Ringing the peer of a personal call.
    case outgoing
    /// The peer is ringing me.
    case incoming
    /// Joining the media room.
    case connecting
    case active
    /// The media connection dropped and is coming back.
    case reconnecting
    case ended(CallEndReason)

    public var ended: Bool { if case .ended = self { return true } else { return false } }
}

public enum CallText {
    /// «3:12» or «1:03:12».
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// The status line under the name on the call screen.
    public static func status(_ phase: CallPhase, video: Bool, group: Bool, connectedFor: TimeInterval?, voice: Bool = false) -> String {
        switch phase {
        case .outgoing: return video ? Strings.Calls.videoCalling : Strings.Calls.calling
        case .incoming: return video ? Strings.Calls.incomingVideoCall : Strings.Calls.incomingCall
        case .connecting: return Strings.Calls.connecting
        case .reconnecting: return Strings.Calls.reconnecting
        case .active: return connectedFor.map(duration) ?? (voice ? Strings.Calls.voiceRoom : group ? Strings.Group.videoChat : Strings.Calls.connected)
        case .ended(let reason): return ended(reason, group: group, duration: connectedFor, voice: voice)
        }
    }

    public static func ended(_ reason: CallEndReason, group: Bool, duration: TimeInterval?, voice: Bool = false) -> String {
        switch reason {
        case .busy: return Strings.Calls.busy
        case .declined: return Strings.Calls.declined
        case .missed: return Strings.Calls.noAnswer
        case .unavailable: return Strings.Calls.notAccepting
        case .failed: return Strings.Calls.failed
        case .endedByAdmin: return voice ? Strings.Calls.roomClosed : Strings.Calls.videoChatEnded
        case .answeredElsewhere: return Strings.Calls.answeredElsewhere
        case .hangup:
            if voice { return Strings.Calls.leftRoom }
            let title = group ? Strings.Calls.videoChatEnded : Strings.Calls.callEnded
            return duration.map { "\(title) · \(Self.duration($0))" } ?? title
        }
    }
}

/// A call as its chat remembers it: the `call` of a service message whose sender is
/// who called, or who started the video chat.
public struct CallRecord: Codable, Equatable, Sendable {
    public var id: String
    public var video: Bool
    /// How a personal call ended: `hangup` (it took place), `missed`, `declined`, `busy`, `failed`.
    public var reason: String?
    /// Seconds of talk: a personal call that took place, an ended video chat.
    public var duration: Int?
    /// The call had more people in it; `duration` is the reader's own time.
    public var group: Bool?

    public init(id: String, video: Bool, reason: String? = nil, duration: Int? = nil, group: Bool? = nil) {
        self.id = id; self.video = video; self.reason = reason; self.duration = duration; self.group = group
    }

    /// A call to the reader that they did not take: what the calls tab counts and paints red.
    public func missed(outgoing: Bool) -> Bool { !outgoing && (reason == "missed" || reason == "busy") }
    /// A call that never connected, from either side.
    public var unanswered: Bool { reason != nil && reason != "hangup" }
}

/// How a call's record reads: «Исходящий звонок», «Пропущенный видеозвонок», «Отменённый звонок».
public enum CallRecordText {
    /// Whole phrases, one per kind and medium: other languages do not build them from parts.
    public static func title(_ record: CallRecord, outgoing: Bool) -> String {
        let video = record.video
        // A call that took place with more people in it reads as what it was; one that did not connect, as any call.
        if record.group == true, record.reason == "hangup" || record.reason == nil { return video ? Strings.Calls.groupRecordVideo : Strings.Calls.groupRecordAudio }
        switch (outgoing, record.reason) {
        case (true, "hangup"), (true, nil): return video ? Strings.Calls.outgoingVideo : Strings.Calls.outgoingAudio
        // The person was in another call: said as it is, or the caller reads a cancelled call they never cancelled.
        case (true, "busy"): return video ? Strings.Calls.busyVideo : Strings.Calls.busyAudio
        // Not answered or declined: from the caller's side the call was cancelled.
        case (true, _): return video ? Strings.Calls.cancelledVideo : Strings.Calls.cancelledAudio
        case (false, "declined"): return video ? Strings.Calls.declinedVideo : Strings.Calls.declinedAudio
        case (false, "hangup"), (false, nil): return video ? Strings.Calls.incomingVideo : Strings.Calls.incomingAudio
        case (false, _): return video ? Strings.Calls.missedVideo : Strings.Calls.missedAudio
        }
    }

    /// «45 с», «3 мин», «1 ч 5 мин».
    public static func length(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        if seconds < 60 { return Strings.Calls.lengthSeconds(seconds) }
        let minutes = (seconds + 30) / 60
        if minutes < 60 { return Strings.Calls.lengthMinutes(minutes) }
        return minutes % 60 == 0 ? Strings.Calls.lengthHours(minutes / 60) : Strings.Calls.lengthHoursMinutes(minutes / 60, minutes % 60)
    }

    /// The chat list's line: «📞 Исходящий звонок · 3 мин» (the mark is drawn as an icon, `PreviewMark`).
    public static func preview(_ record: CallRecord, outgoing: Bool) -> String {
        let length = record.unanswered ? nil : record.duration.map(Self.length)
        return "\(PreviewMark.call.rawValue) \(title(record, outgoing: outgoing))" + (length.map { " · \($0)" } ?? "")
    }
}
