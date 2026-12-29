import UIKit

/// Edge effect behind floating chat controls: the chat
/// background is laid over the messages with a long, eased fade, so content
/// stays faintly visible under the glass and dims towards the screen edge.
///
/// At the top it is Telegram's edge throughout: three quarters of the background over the status bar and the bar,
/// with no opaque band, so content still shows faintly under the clock and the buttons. Neither
/// edge blurs: the owner had the top's blur removed, and then the bottom edge itself under the tab bar and the composer, so no screen lays `.bottom` now; with it, it keeps its opaque band and the denser tint.
final class ChatEdgeBlurView: UIView {
    enum Edge { case top, bottom }

    /// Chat background colour; the effect reads as "more background", not as a tint.
    var color: UIColor = .clear { didSet { tintView.backgroundColor = color } }
    /// Distance over which the effect fades from `intensity` to fully clear.
    var fadeLength: CGFloat = 60 { didSet { if fadeLength != oldValue { maskSize = .zero; setNeedsLayout() } } }
    /// Distance from the screen edge held at the edge's strongest: the status bar and the bar's controls. Opaque at the
    /// bottom; at the top only `intensity`.
    var solidLength: CGFloat = 0 { didSet { if solidLength != oldValue { maskSize = .zero; setNeedsLayout() } } }

    /// The chat's own top edge: Messages' (measured on iOS 26.5): lighter over a dark chat, denser over a light
    /// one, let go softly from the bar's buttons to a little under the name. The other screens keep the edge above.
    /// On iOS 26 an open chat has the system's soft edge instead (`setSoftTopEdge`), and this one stands there only while
    /// selecting, searching and in the comments sheet.
    var asMessages = false { didSet { if asMessages != oldValue { maskSize = .zero; setNeedsLayout() } } }
    /// A plain title stands in the bar («Выбрано: N»), with no photo or glass of its own: the messages under it only just show.
    var underTitle = false { didSet { if underTitle != oldValue { maskSize = .zero; setNeedsLayout() } } }
    /// How far the fade starts above the header's foot and ends under it, in Messages.
    static let messagesFade: (above: CGFloat, below: CGFloat) = (74, 36)

    private let edge: Edge
    private let tintView = UIView()
    private let fade = CAGradientLayer()
    private var maskSize: CGSize = .zero
    private var intensity: CGFloat {
        if underTitle { return 0.92 }
        if asMessages { return traitCollection.userInterfaceStyle == .dark ? 0.59 : 0.84 }
        return edge == .top ? 0.75 : 0.85
    }
    private var solidAlpha: CGFloat { edge == .top ? intensity : 1 }
    private static let samples = 24

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        tintView.layer.mask = fade
        addSubview(tintView)
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        tintView.frame = bounds
        guard maskSize != bounds.size else { return }
        maskSize = bounds.size
        let height = max(1, bounds.height)
        let length = min(fadeLength, height)
        // `solidAlpha` over the status bar, then `intensity` until the fade starts, then an eased falloff: slow near
        // the controls, quick in the middle, with a long faint tail into content.
        let solid = min(solidLength, max(0, height - length - 12))
        var alphas: [CGFloat] = [solidAlpha]
        var locations: [NSNumber] = [0]
        if solid > 0 {
            alphas += [solidAlpha, intensity]
            locations += [NSNumber(value: Double(solid / height)), NSNumber(value: Double((solid + 12) / height))]
        } else {
            alphas = [intensity]
        }
        for index in 0...Self.samples {
            let t = CGFloat(index) / CGFloat(Self.samples)
            alphas.append(intensity * (asMessages ? Self.messagesFalloff(t) : Self.falloff(t)))
            locations.append(NSNumber(value: Double((height - length + t * length) / height)))
        }
        if edge == .bottom {
            alphas.reverse()
            locations = locations.reversed().map { NSNumber(value: 1 - $0.doubleValue) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.colors = alphas.map { UIColor(white: 0, alpha: $0).cgColor }
        fade.locations = locations
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard asMessages, previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
        maskSize = .zero
        setNeedsLayout()
    }

    /// Messages' fade every tenth of its length.
    private static let messagesSteps: [CGFloat] = [1, 0.985, 0.955, 0.88, 0.77, 0.61, 0.43, 0.265, 0.135, 0.045, 0]
    private static func messagesFalloff(_ t: CGFloat) -> CGFloat {
        let at = max(0, min(1, t)) * CGFloat(messagesSteps.count - 1)
        let index = min(Int(at), messagesSteps.count - 2)
        return messagesSteps[index] + (messagesSteps[index + 1] - messagesSteps[index]) * (at - CGFloat(index))
    }

    /// 1 at the solid side, 0 at the clear side.
    private static func falloff(_ t: CGFloat) -> CGFloat {
        let curve = { (x: CGFloat) in 1 / (1 + pow(x / 0.47, 4)) }
        let floor = curve(1)
        return max(0, min(1, (curve(t) - floor) / (1 - floor)))
    }
}

extension UIScrollView {
    /// No soft edge where the content runs under the tab bar: iOS 26 lays one by itself.
    func hidesBottomScrollEdge() {
        if #available(iOS 26.0, *) { bottomEdgeEffect.isHidden = true }
    }
}
