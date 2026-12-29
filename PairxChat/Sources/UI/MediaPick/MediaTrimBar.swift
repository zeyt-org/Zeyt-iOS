import AVFoundation
import UIKit

/// The video's frames in a strip with a handle at each end, as the Photos app's and Signal's trimmers: the part between
/// the handles is what is sent. The handles never come closer than MediaEdit.minimumTrim.
final class MediaTrimBar: UIControl {
    enum Handle { case start, end }

    private(set) var duration: Double = 0
    private(set) var start: Double = 0
    private(set) var end: Double = 0
    /// The handle being dragged, while it is.
    private(set) var active: Handle?
    /// Where the playing video is, in seconds; nil hides the line.
    var playhead: Double? { didSet { setNeedsLayout() } }
    /// A handle moved (continuously) and let go (`ended`).
    var onChange: ((_ start: Double, _ end: Double, _ handle: Handle, _ ended: Bool) -> Void)?

    private let strip = UIView()
    private var frames: [UIImageView] = []
    private let dimStart = UIView(), dimEnd = UIView()
    private let frameView = UIView()
    private let startHandle = UIImageView(), endHandle = UIImageView()
    private let line = UIView()
    private var generator: AVAssetImageGenerator?
    private var framesWidth: CGFloat = 0
    private weak var asset: AVAsset?

    static let handleWidth: CGFloat = 16
    static let height: CGFloat = 48

    override init(frame: CGRect) {
        super.init(frame: frame)
        strip.clipsToBounds = true
        strip.layer.cornerRadius = 8
        strip.layer.cornerCurve = .continuous
        strip.backgroundColor = UIColor(white: 0.15, alpha: 1)
        addSubview(strip)
        for dim in [dimStart, dimEnd] { dim.backgroundColor = UIColor.black.withAlphaComponent(0.6); dim.isUserInteractionEnabled = false; addSubview(dim) }
        frameView.layer.borderColor = UIColor.white.cgColor
        frameView.layer.borderWidth = 2
        frameView.layer.cornerRadius = 8
        frameView.layer.cornerCurve = .continuous
        frameView.isUserInteractionEnabled = false
        addSubview(frameView)
        let chevron = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        for (handle, symbol) in [(startHandle, "chevron.compact.left"), (endHandle, "chevron.compact.right")] {
            handle.image = UIImage(systemName: symbol, withConfiguration: chevron)
            handle.tintColor = .black
            handle.contentMode = .center
            handle.backgroundColor = .white
            handle.layer.cornerRadius = 6
            handle.layer.cornerCurve = .continuous
            addSubview(handle)
        }
        startHandle.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        endHandle.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        line.backgroundColor = .white
        line.layer.cornerRadius = 1
        line.isUserInteractionEnabled = false
        addSubview(line)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        isAccessibilityElement = true
        accessibilityLabel = Strings.Attach.trim
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: Self.height) }

    /// Shows a video and its kept part; the frames are taken once per video and width.
    func show(_ asset: AVAsset, duration: Double, trim: ClosedRange<Double>?) {
        if self.asset !== asset { self.asset = asset; framesWidth = 0; frames.forEach { $0.removeFromSuperview() }; frames = [] }
        self.duration = max(duration, 0.01)
        start = trim?.lowerBound ?? 0
        end = trim?.upperBound ?? self.duration
        accessibilityValue = "\(Self.clock(start)) – \(Self.clock(end))"
        setNeedsLayout()
    }

    /// The frames' strip between the handles; empty (never the null rect `insetBy` gives) while the bar has no width.
    private var track: CGRect {
        CGRect(x: Self.handleWidth, y: 0, width: max(0, bounds.width - Self.handleWidth * 2), height: bounds.height)
    }
    private func x(_ seconds: Double) -> CGFloat { track.minX + track.width * CGFloat(seconds / duration) }
    private func seconds(_ x: CGFloat) -> Double { Double((x - track.minX) / max(track.width, 1)) * duration }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard track.width > 0, duration > 0 else { return }
        strip.frame = track
        let left = x(start), right = x(end)
        dimStart.frame = CGRect(x: track.minX, y: 0, width: max(0, left - track.minX), height: bounds.height)
        dimEnd.frame = CGRect(x: right, y: 0, width: max(0, track.maxX - right), height: bounds.height)
        startHandle.frame = CGRect(x: left - Self.handleWidth, y: 0, width: Self.handleWidth, height: bounds.height)
        endHandle.frame = CGRect(x: right, y: 0, width: Self.handleWidth, height: bounds.height)
        frameView.frame = CGRect(x: left - Self.handleWidth, y: 0, width: right - left + Self.handleWidth * 2, height: bounds.height)
        if let playhead, active == nil, playhead >= start, playhead <= end {
            line.isHidden = false
            line.frame = CGRect(x: x(playhead) - 1, y: 4, width: 2, height: bounds.height - 8)
        } else { line.isHidden = true }
        if abs(framesWidth - track.width) > 1, track.width > 0 { takeFrames() }
    }

    /// As many frames as fill the strip at the video's proportion.
    private func takeFrames() {
        guard let asset else { return }
        framesWidth = track.width
        generator?.cancelAllCGImageGeneration()
        frames.forEach { $0.removeFromSuperview() }
        let side = bounds.height
        let count = max(1, Int((track.width / (side * 0.75)).rounded(.up)))
        let width = track.width / CGFloat(count)
        frames = (0..<count).map { index in
            let view = UIImageView(frame: CGRect(x: CGFloat(index) * width, y: 0, width: width + 0.5, height: side))
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            strip.addSubview(view)
            return view
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side * 3, height: side * 3)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        self.generator = generator
        let times = (0..<count).map { NSValue(time: CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600)) }
        let views = frames
        generator.generateCGImagesAsynchronously(forTimes: times) { requested, image, _, _, _ in
            guard let image, let index = times.firstIndex(where: { $0.timeValue == requested }) else { return }
            let picture = UIImage(cgImage: image)
            DispatchQueue.main.async { if index < views.count { views[index].image = picture } }
        }
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let toStart = abs(point.x - (x(start) - Self.handleWidth / 2)), toEnd = abs(point.x - (x(end) + Self.handleWidth / 2))
            guard min(toStart, toEnd) < 36 else { active = nil; return }
            active = toStart < toEnd ? .start : .end
            UISelectionFeedbackGenerator().selectionChanged()
            fallthrough
        case .changed:
            guard let active else { return }
            let shortest = min(MediaEdit.minimumTrim, duration)
            if active == .start { start = min(max(0, seconds(point.x + Self.handleWidth / 2)), end - shortest) }
            else { end = max(min(duration, seconds(point.x - Self.handleWidth / 2)), start + shortest) }
            setNeedsLayout(); layoutIfNeeded()
            onChange?(start, end, active, false)
        case .ended, .cancelled:
            guard let active else { return }
            self.active = nil
            accessibilityValue = "\(Self.clock(start)) – \(Self.clock(end))"
            onChange?(start, end, active, true)
            setNeedsLayout()
        default: break
        }
    }

    override func accessibilityIncrement() { nudge(1) }
    override func accessibilityDecrement() { nudge(-1) }
    /// VoiceOver moves the end by a second.
    private func nudge(_ step: Double) {
        end = min(duration, max(start + min(MediaEdit.minimumTrim, duration), end + step))
        setNeedsLayout()
        onChange?(start, end, .end, true)
    }

    /// 0:07, 1:23, 1:02:03.
    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
}
