import AVFoundation
import UIKit

/// The video's cover: the frames of the part kept in a strip, a frame dragged along it, the frame
/// itself large above. «Готово» keeps it; the cover goes as the video's picture until it plays.
final class MediaCoverPicker: UIViewController {
    var onPick: ((Double) -> Void)?

    private let asset: AVAsset
    private let range: ClosedRange<Double>
    private var time: Double
    private let preview = UIImageView()
    private let strip = UIView()
    private let handle = AdjustableView()
    private let handleImage = UIImageView()
    private var frames: [UIImageView] = []
    private let generator: AVAssetImageGenerator
    private var pending: Double?
    private var loading = false

    init(asset: AVAsset, range: ClosedRange<Double>, time: Double) {
        self.asset = asset
        self.range = range
        self.time = min(max(time, range.lowerBound), range.upperBound)
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1080, height: 1080)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        let title = UILabel()
        title.text = Strings.Attach.cover
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white
        let done = UIButton(configuration: {
            var config = UIButton.Configuration.plain()
            config.baseForegroundColor = .pairxAccentFill
            config.attributedTitle = AttributedString(Strings.Common.done, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
            return config
        }(), primaryAction: UIAction { [weak self] _ in
            guard let self, !self.isBeingDismissed else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.onPick?(self.time)
            self.dismiss(animated: true)
        })
        preview.contentMode = .scaleAspectFit
        preview.layer.cornerRadius = 12
        preview.layer.cornerCurve = .continuous
        preview.clipsToBounds = true
        let hint = UILabel()
        hint.text = Strings.Attach.coverHint
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = UIColor.white.withAlphaComponent(0.6)
        hint.textAlignment = .center
        strip.layer.cornerRadius = 8
        strip.layer.cornerCurve = .continuous
        strip.clipsToBounds = true
        strip.backgroundColor = UIColor(white: 0.18, alpha: 1)
        handle.layer.borderColor = UIColor.white.cgColor
        handle.layer.borderWidth = 3
        handle.layer.cornerRadius = 8
        handle.layer.cornerCurve = .continuous
        handle.clipsToBounds = true
        handleImage.contentMode = .scaleAspectFill
        handle.addSubview(handleImage)
        handle.isAccessibilityElement = true
        handle.accessibilityLabel = Strings.Attach.cover
        handle.accessibilityTraits = .adjustable
        handle.onStep = { [weak self] by in self?.step(by) }
        for item in [title, done, preview, hint, strip, handle] as [UIView] { item.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(item) }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: guide.topAnchor, constant: 18),
            title.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            done.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -8),
            preview.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),
            preview.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            preview.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            preview.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -16),
            hint.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            hint.bottomAnchor.constraint(equalTo: strip.topAnchor, constant: -12),
            strip.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            strip.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            strip.heightAnchor.constraint(equalToConstant: 52),
            strip.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -24),
        ])
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        view.addGestureRecognizer(pan)
        strip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapStrip(_:))))
        show(time)
    }

    private var stripReady = false
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !stripReady, strip.bounds.width > 0 { stripReady = true; fillStrip() }
        placeHandle()
    }

    /// The strip of frames along the part kept.
    private func fillStrip() {
        let side = strip.bounds.height
        let count = max(1, Int((strip.bounds.width / (side * 0.7)).rounded(.up)))
        let width = strip.bounds.width / CGFloat(count)
        frames = (0..<count).map { index in
            let view = UIImageView(frame: CGRect(x: CGFloat(index) * width, y: 0, width: width + 0.5, height: side))
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            view.alpha = 0.6
            strip.addSubview(view)
            return view
        }
        let small = AVAssetImageGenerator(asset: asset)
        small.appliesPreferredTrackTransform = true
        small.maximumSize = CGSize(width: side * 3, height: side * 3)
        let span = range.upperBound - range.lowerBound
        let times = (0..<count).map { NSValue(time: CMTime(seconds: range.lowerBound + span * (Double($0) + 0.5) / Double(count), preferredTimescale: 600)) }
        let views = frames
        small.generateCGImagesAsynchronously(forTimes: times) { requested, image, _, _, _ in
            guard let image, let index = times.firstIndex(where: { $0.timeValue == requested }) else { return }
            let picture = UIImage(cgImage: image)
            DispatchQueue.main.async { if index < views.count { views[index].image = picture } }
        }
    }

    private func placeHandle() {
        let span = max(range.upperBound - range.lowerBound, 0.001)
        let width: CGFloat = 40
        let x = strip.frame.minX + CGFloat((time - range.lowerBound) / span) * max(0, strip.frame.width - width)
        handle.frame = CGRect(x: x, y: strip.frame.minY - 6, width: width, height: strip.frame.height + 12)
        handleImage.frame = handle.bounds
        handle.accessibilityValue = MediaTrimBar.clock(time - range.lowerBound)
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) { move(to: gesture.location(in: view).x) }
    @objc private func tapStrip(_ gesture: UITapGestureRecognizer) { move(to: gesture.location(in: view).x) }

    private func move(to x: CGFloat) {
        let width = max(1, strip.frame.width - 40)
        let fraction = Double(min(max(0, (x - strip.frame.minX - 20) / width), 1))
        time = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
        placeHandle()
        show(time)
    }

    /// The frame at `seconds`, large and in the handle; while one is being made, only the newest asked waits.
    private func show(_ seconds: Double) {
        guard !loading else { pending = seconds; return }
        loading = true
        let generator = generator
        Task { [weak self] in
            let image = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
            guard let self else { return }
            if let image { let picture = UIImage(cgImage: image); self.preview.image = picture; self.handleImage.image = picture }
            self.loading = false
            if let next = self.pending { self.pending = nil; self.show(next) }
        }
    }

    /// VoiceOver turns the handle itself, not the screen it is on.
    private final class AdjustableView: UIView {
        var onStep: ((Double) -> Void)?
        override func accessibilityIncrement() { onStep?(1) }
        override func accessibilityDecrement() { onStep?(-1) }
    }
    private func step(_ by: Double) {
        time = min(range.upperBound, max(range.lowerBound, time + by))
        placeHandle(); show(time)
    }
}
