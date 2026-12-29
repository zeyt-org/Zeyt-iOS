import Foundation

/// What the bubble of a just recorded voice message draws until the server's own waveform arrives:
/// the same 64 levels (`media_probe.rs`), taken from the recorder's meter instead of the decoded sound.
public enum VoiceWaveform {
    public static let count = 64

    /// The meter reports decibels below full scale; the levels are built from linear peaks.
    public static func amplitude(decibels: Float) -> Float { decibels.isFinite ? min(1, pow(10, decibels / 20)) : 0 }

    /// `amplitudes` are peaks in 0...1, evenly spaced over the recording; a short recording repeats its samples.
    public static func levels(_ amplitudes: [Float]) -> [Int] {
        guard !amplitudes.isEmpty else { return [] }
        return (0..<count).map { index in
            let start = index * amplitudes.count / count, end = max(start + 1, (index + 1) * amplitudes.count / count)
            let peak = amplitudes[start..<end].reduce(Float(0)) { max($0, $1.isFinite ? min(1, abs($1)) : 0) }
            return Int((peak.squareRoot() * 255).rounded())
        }
    }
}
