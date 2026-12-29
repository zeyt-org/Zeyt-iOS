import Foundation

/// Where the sound of a call comes out, as the call's button shows it.
public struct CallAudioOutput: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case earpiece, speaker, headphones, bluetooth, car, airPlay }
    public let kind: Kind
    /// The device's own name («AirPods Pro — Анна»); empty for the phone's earpiece and speaker.
    public let name: String

    public init(_ kind: Kind, name: String = "") { self.kind = kind; self.name = name }

    /// Not the phone itself: a headset, a car.
    public var external: Bool { kind != .earpiece && kind != .speaker }

    /// The SF Symbol of the output. iOS does not tell an app the model, so AirPods are known by their name; renamed without the
    /// word they are headphones.
    public var symbol: String {
        switch kind {
        case .earpiece: return "speaker.fill"
        case .speaker: return "speaker.wave.3.fill"
        case .headphones: return "headphones"
        case .car: return "car.fill"
        case .airPlay: return "airplayaudio"
        case .bluetooth:
            let name = name.lowercased()
            guard name.contains("airpods") else { return name.contains("beats") ? "beats.headphones" : "headphones" }
            return name.contains("max") ? "airpodsmax" : name.contains("pro") ? "airpodspro" : "airpods"
        }
    }
}

/// What the call wants of the loudspeaker, apart from where the sound is now.
///
/// Two wants, not one. A call with video *prefers* the speaker to the earpiece, and never takes the sound from a headset or a car
/// for it. The person may *choose* the speaker over a headset too; that holds until the sound moves to a device.
public struct CallSpeakerWish: Equatable, Sendable {
    /// `settled`: nobody's doing, only what came of the call's own setting of the route a moment later.
    public enum Cause: Equatable, Sendable { case deviceCame, deviceGone, settled, other }
    public private(set) var preferred = false
    public private(set) var chosen = false

    public init() {}

    /// A new call, or its first camera: the speaker instead of the earpiece, or not.
    public mutating func prefer(_ on: Bool) { preferred = on; if !on { chosen = false } }
    /// The call's button.
    public mutating func choose(_ on: Bool) { chosen = on; if !on { preferred = false } }

    /// Whether the output is to be overridden to the speaker, with a headset or a car connected (`external`) or not.
    public func overrides(external: Bool) -> Bool { chosen || (preferred && !external) }

    /// The sound moved, and not by the call: the system's panel, a device. The wish follows it, so the next activation of the
    /// session does not undo what the person did. True: the route is to be set again by the wish.
    public mutating func follow(_ route: CallAudioOutput.Kind, cause: Cause, external: Bool) -> Bool {
        switch route {
        case .speaker:
            // Put in during a call, a headset takes the sound, as in the Phone app.
            if cause == .deviceCame, external { chosen = false; return true }
            if !overrides(external: external) { chosen = true }
            return false
        case .earpiece:
            // The headset left a call with video: back to the speaker, not to a phone held in front of the face.
            if cause == .deviceGone, preferred || chosen { return true }
            // A headset that is connected but lies on the table does not take the sound left to it.
            if cause == .settled, preferred, !chosen { chosen = true; return true }
            preferred = false; chosen = false
            return false
        default:
            chosen = false
            return false
        }
    }
}

/// «Вы говорите, но микрофон выключен»: when to say so. Fed with the system's own word that speech began or ended while the
/// microphone is muted; it never sees the sound. Times are seconds of any steady clock.
public struct CallMutedTalkRule: Sendable {
    /// Speech this long is talking, not a cough.
    public static let least: TimeInterval = 1.2
    /// The end of the sentence one muted oneself in does not count.
    public static let settle: TimeInterval = 1
    public static let visible: TimeInterval = 5
    /// Shown again no sooner than this after the last time.
    public static let pause: TimeInterval = 30

    public private(set) var shown = false
    private var mutedAt: TimeInterval?
    private var speechAt: TimeInterval?
    private var shownAt: TimeInterval?

    public init() {}

    public mutating func muted(_ on: Bool, at now: TimeInterval) {
        guard on != (mutedAt != nil) else { return }
        mutedAt = on ? now : nil
        speechAt = nil
        if !on { shown = false }
    }

    public mutating func speech(_ on: Bool, at now: TimeInterval) {
        advance(to: now)
        guard mutedAt != nil else { return }
        speechAt = on ? speechAt ?? now : nil
    }

    /// When `advance` is due next, if nothing else happens.
    public var next: TimeInterval? {
        if shown { return shownAt.map { $0 + Self.visible } }
        guard let mutedAt, let speechAt else { return nil }
        return max(max(speechAt, mutedAt + Self.settle) + Self.least, (shownAt ?? -.infinity) + Self.pause)
    }

    public mutating func advance(to now: TimeInterval) {
        guard let due = next, now >= due else { return }
        shown.toggle()
        // The next time takes new speech: an end the system never reported does not repeat the hint for ever.
        if shown { shownAt = now; speechAt = nil }
    }
}
