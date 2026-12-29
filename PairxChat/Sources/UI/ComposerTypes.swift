import PhotosUI
import SwiftUI

// MARK: - Shared Types

enum ChatInputMode: String, CustomStringConvertible {
    case mic, camera
    var description: String { rawValue }
}

enum ChatRecordingState: String, Equatable, CustomStringConvertible {
    case idle, voiceRecording, voiceLocked, videoCircleRecording, videoCircleLocked
    var description: String { rawValue }

    var isAnyRecording: Bool { self != .idle }
    var isVoiceRecording: Bool { self == .voiceRecording || self == .voiceLocked }
}

