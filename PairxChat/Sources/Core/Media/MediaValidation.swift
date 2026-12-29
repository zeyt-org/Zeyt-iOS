import Foundation

public enum MediaLimits {
    public static let photoBytes = 2 * 1024 * 1024
    public static let previewBytes = 131_072
    public static let mediaBytes = 10 * 1024 * 1024
    public static let voiceBytes = 2 * 1024 * 1024
    public static let voiceSeconds: Double = 120
    public static let voiceMinimumSeconds: Double = 0.5
    /// A round video message: minute, and a tap shorter than a second is not a message.
    public static let videoCircleSeconds: Double = 60
    public static let videoCircleMinimumSeconds: Double = 1
    public static let photoLongEdge = 1600
}

public enum MediaValidation {
    public static func isJPEG(_ data: Data) -> Bool { data.count >= 3 && data[data.startIndex] == 0xff && data[data.startIndex + 1] == 0xd8 && data[data.startIndex + 2] == 0xff }

    /// Rejects traversal, control and bidirectional characters, and names over 240 UTF-8 bytes.
    public static func safeMediaName(_ name: String) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = name.unicodeScalars.contains { scalar in
            scalar == "/" || scalar == "\\" || scalar.value < 0x20 || (0x7f...0x9f).contains(scalar.value)
                || (0x202a...0x202e).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
                || scalar.value == 0x200e || scalar.value == 0x200f || scalar.value == 0x061c
        }
        if clean.isEmpty || clean == "." || clean == ".." || forbidden || clean.utf8.count > OutboxLimits.nameChars { throw ChatError.server(code: 0, message: Strings.Media.badFileName, reason: ChatError.lasting) }
        return clean
    }

    public static func mediaSize(_ size: Int64) -> String {
        if size < 1024 * 1024 { return Strings.Media.sizeKb(max(1, Int((Double(size) / 1024).rounded(.up)))) }
        return Strings.Media.sizeMb(String(format: "%.1f", Double(size) / 1024 / 1024))
    }

    /// Picker photos arrive as JPEG bytes; the outbox keeps them as base64 like the TypeScript layer.
    public static func photoBytes(base64 image: String) throws -> Data {
        guard !image.isEmpty, image.count <= OutboxLimits.photoBase64Chars, OutboxValidation.isBase64(image), let data = Data(base64Encoded: image), isJPEG(data), data.count <= MediaLimits.photoBytes else {
            throw ChatError.server(code: 0, message: Strings.Media.badPhoto, reason: ChatError.lasting)
        }
        return data
    }
}
