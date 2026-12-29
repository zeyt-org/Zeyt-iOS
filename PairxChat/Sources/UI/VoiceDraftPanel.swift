import AVFoundation
import UIKit

/// A paused voice recording in the field: play it, see its waveform, and trim it by the handles at the
/// waveform's ends before it goes out (VoiceDraft). Only the kept part plays.
final class VoiceDraftPanel: UIView {
    /// The shortest part the handles keep, and the shortest recording they are offered for.
    private static let minimumKept: TimeInterval = 1
    private static let trimmableFrom: TimeInterval = 2

    private let playButton = UIButton(type: .system)
    private let waveform = DraftWaveformView()
    private let durationLabel = UILabel()
    private let startHandle = TrimHandle()
    private let endHandle = TrimHandle()

    private var player: AVPlayer?
    private var timeObserver: Any?
    private(set) var duration: TimeInterval = 0
    private var kept: ClosedRange<TimeInterval> = 0...0
    private var playing = false { didSet { if playing != oldValue { updatePlayButton() } } }

    /// The part to send, or nil for the whole recording.
    var trim: ClosedRange<TimeInterval>? {
        kept.lowerBound > 0.05 || kept.upperBound < duration - 0.05 ? kept : nil
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = .pairxAccentFill
        config.baseForegroundColor = .pairxOnAccentFill
        config.contentInsets = .zero
        playButton.configuration = config
        playButton.addAction(UIAction { [weak self] _ in self?.togglePlayback() }, for: .touchUpInside)
        addSubview(playButton)
        waveform.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(waveformTapped(_:))))
        addSubview(waveform)
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        durationLabel.textColor = .secondaryLabel
        durationLabel.textAlignment = .center
        addSubview(durationLabel)
        for (handle, start) in [(startHandle, true), (endHandle, false)] {
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: start ? #selector(startMoved(_:)) : #selector(endMoved(_:))))
            handle.accessibilityLabel = start ? Strings.Composer.trimStart : Strings.Composer.trimEnd
            handle.onAdjust = { [weak self] step in self?.adjust(start: start, by: step) }
            addSubview(handle)
        }
        updatePlayButton()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
    }

    /// Shows the recording `asset`, `duration` seconds long with the meter's `levels`; the handles start at its ends.
    func show(asset: AVAsset, duration: TimeInterval, levels: [Float]) {
        stop()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        self.duration = duration
        kept = 0...duration
        waveform.levels = levels
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            self?.tick(time.seconds)
        }
        self.player = player
        let trimmable = duration >= Self.trimmableFrom
        startHandle.isHidden = !trimmable
        endHandle.isHidden = !trimmable
        tick(0)
        setNeedsLayout()
    }

    /// Forgets the recording shown: recording went on, and the handles no longer mean anything.
    func clear() {
        stop()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player = nil
        duration = 0
        kept = 0...0
    }

    /// Stops listening (a recording goes on, is sent or deleted).
    func stop() {
        player?.pause()
        playing = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.height, 32)
        playButton.frame = CGRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        let labelWidth: CGFloat = 46
        durationLabel.frame = CGRect(x: bounds.width - labelWidth, y: 0, width: labelWidth, height: bounds.height)
        // Room for a handle each side of the waveform, so they never cover its first or last bar.
        let left = playButton.frame.maxX + 8 + TrimHandle.width, right = durationLabel.frame.minX - 6 - TrimHandle.width
        waveform.frame = CGRect(x: left, y: 4, width: max(0, right - left), height: bounds.height - 8)
        placeHandles()
    }

    // MARK: - Playback

    private func togglePlayback() {
        guard let player else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if playing { stop(); return }
        let now = player.currentTime().seconds
        if !(kept.lowerBound..<kept.upperBound - 0.05).contains(now) { seek(kept.lowerBound) }
        player.play()
        playing = true
    }

    @objc private func waveformTapped(_ tap: UITapGestureRecognizer) {
        guard duration > 0, waveform.bounds.width > 0 else { return }
        let at = Double(tap.location(in: waveform).x / waveform.bounds.width) * duration
        seek(min(max(at, kept.lowerBound), kept.upperBound - 0.1))
        if !playing { player?.play(); playing = true }
    }

    private func seek(_ seconds: TimeInterval) {
        player?.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        tick(seconds)
    }

    private func tick(_ seconds: TimeInterval) {
        let at = seconds.isFinite ? seconds : 0
        // The kept part ends: back to its start, ready to play again.
        if playing, at >= kept.upperBound {
            stop()
            seek(kept.lowerBound)
            return
        }
        waveform.update(kept: fractions(kept), played: duration > 0 ? at / duration : 0, playing: playing)
        let shown = playing ? at - kept.lowerBound : kept.upperBound - kept.lowerBound
        durationLabel.text = Self.clock(shown)
    }

    private func updatePlayButton() {
        let symbol = UIImage(systemName: playing ? "pause.fill" : "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        playButton.configuration?.image = symbol
        playButton.accessibilityLabel = playing ? Strings.Composer.stopPlayingRecording : Strings.Composer.playRecording
    }

    // MARK: - Trim

    @objc private func startMoved(_ pan: UIPanGestureRecognizer) { moved(pan, start: true) }
    @objc private func endMoved(_ pan: UIPanGestureRecognizer) { moved(pan, start: false) }

    private func moved(_ pan: UIPanGestureRecognizer, start: Bool) {
        guard duration > 0, waveform.bounds.width > 0 else { return }
        if pan.state == .began { stop(); UISelectionFeedbackGenerator().selectionChanged() }
        let x = pan.location(in: waveform).x
        let at = min(max(Double(x / waveform.bounds.width) * duration, 0), duration)
        setKept(start: start, to: at)
        // A handle let go plays from where the part now starts, or the last second before it ends.
        if pan.state == .ended, let player {
            seek(start ? kept.lowerBound : max(kept.lowerBound, kept.upperBound - 1))
            player.play()
            playing = true
        }
    }

    private func adjust(start: Bool, by step: TimeInterval) {
        stop()
        setKept(start: start, to: (start ? kept.lowerBound : kept.upperBound) + step)
    }

    private func setKept(start: Bool, to seconds: TimeInterval) {
        if start {
            kept = min(max(0, seconds), kept.upperBound - Self.minimumKept)...kept.upperBound
        } else {
            kept = kept.lowerBound...max(min(duration, seconds), kept.lowerBound + Self.minimumKept)
        }
        placeHandles()
        if !playing { seek(kept.lowerBound) } else { tick(player?.currentTime().seconds ?? 0) }
    }

    private func placeHandles() {
        let part = fractions(kept), frame = waveform.frame
        let width = TrimHandle.width
        startHandle.frame = CGRect(x: frame.minX + frame.width * part.lowerBound - width, y: 0, width: width, height: bounds.height)
        endHandle.frame = CGRect(x: frame.minX + frame.width * part.upperBound, y: 0, width: width, height: bounds.height)
        startHandle.accessibilityValue = Self.clock(kept.lowerBound)
        endHandle.accessibilityValue = Self.clock(kept.upperBound)
    }

    private func fractions(_ range: ClosedRange<TimeInterval>) -> ClosedRange<Double> {
        guard duration > 0 else { return 0...1 }
        return (range.lowerBound / duration)...(range.upperBound / duration)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// One end of the kept part: a slim bar, with a wider area to catch the finger.
private final class TrimHandle: UIView {
    static let width: CGFloat = 10
    private let bar = UIView()
    /// VoiceOver moves the end by a second.
    var onAdjust: ((TimeInterval) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        bar.backgroundColor = .pairxAccentFill
        bar.layer.cornerRadius = 2
        bar.isUserInteractionEnabled = false
        addSubview(bar)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        bar.frame = CGRect(x: (bounds.width - 4) / 2, y: 4, width: 4, height: max(0, bounds.height - 8))
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -12, dy: -6).contains(point)
    }

    override func accessibilityIncrement() { onAdjust?(1) }
    override func accessibilityDecrement() { onAdjust?(-1) }
}

/// The recording's bars: the kept part in the text's colour, its played part in the accent, the cut-off parts faint.
private final class DraftWaveformView: UIView {
    var levels: [Float] = [] { didSet { setNeedsLayout() } }
    private var bars: [CALayer] = []
    private var kept: ClosedRange<Double> = 0...1
    private var played: Double = 0
    private var playing = false

    func update(kept: ClosedRange<Double>, played: Double, playing: Bool) {
        self.kept = kept
        self.played = played
        self.playing = playing
        paint()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pitch: CGFloat = 4, barWidth: CGFloat = 2.5
        let count = max(1, Int((bounds.width + pitch - barWidth) / pitch))
        while bars.count < count { let bar = CALayer(); bar.cornerRadius = barWidth / 2; layer.addSublayer(bar); bars.append(bar) }
        while bars.count > count { bars.removeLast().removeFromSuperlayer() }
        let peaks = resampled(count)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let height = max(3, CGFloat(peaks[index]) * bounds.height)
            bar.frame = CGRect(x: CGFloat(index) * pitch, y: (bounds.height - height) / 2, width: barWidth, height: height)
        }
        CATransaction.commit()
        paint()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        paint()
    }

    private func paint() {
        guard !bars.isEmpty else { return }
        let inside = UIColor.label.withAlphaComponent(0.55).resolvedColor(with: traitCollection).cgColor
        let outside = UIColor.label.withAlphaComponent(0.15).resolvedColor(with: traitCollection).cgColor
        let accent = UIColor.pairxAccentFill.resolvedColor(with: traitCollection).cgColor
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let at = (Double(index) + 0.5) / Double(bars.count)
            if !kept.contains(at) { bar.backgroundColor = outside }
            else { bar.backgroundColor = (playing || played > kept.lowerBound + 0.001) && at <= played ? accent : inside }
        }
        CATransaction.commit()
    }

    /// The peaks spread over `count` bars, a gentle square root so quiet speech still shows.
    private func resampled(_ count: Int) -> [Float] {
        guard !levels.isEmpty else { return Array(repeating: 0.1, count: count) }
        return (0..<count).map { index in
            let start = index * levels.count / count, end = max(start + 1, (index + 1) * levels.count / count)
            let peak = levels[start..<min(end, levels.count)].reduce(Float(0)) { max($0, $1.isFinite ? min(1, abs($1)) : 0) }
            return max(0.1, peak.squareRoot())
        }
    }
}
