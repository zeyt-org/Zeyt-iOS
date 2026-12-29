import UIKit

/// The chat list's search field, as large messengers have it:
///
/// - Inactive: a 44 pt capsule with a translucent fill, the loupe and «Поиск» (17 pt) centred. It collapses with
///   the list toward its bottom edge: the loupe and the label go first, while the capsule loses its top 14 pt, and
///   the fill last, over its final 16 pt.
/// - Active: the capsule moves under the status bar, turns into the system's Liquid Glass, makes room for the system's
///   round glass close button that slides in from the trailing edge, and the loupe and the label move to the leading
///   edge, where the text field takes over.
///
/// On iOS 26 it behaves as the message composer does (ChatInputToolbar): the loupe, the label and
/// the text field live inside the capsule's interactive glass, so a touch on the field lights and swells it as the
/// system's own; the glass is shaped by the system (a capsule), not clipped by hand; and the field and the close button
/// sit in one glass container, so their glass merges and morphs as the close button slides in and out.
final class ChatListSearchBar: UIView, UITextFieldDelegate {
    static let height: CGFloat = 44
    /// Height of the collapsible slot the bar occupies above the list.
    static let slotHeight: CGFloat = 60
    private static let sideInset: CGFloat = 16
    private static let closeSize: CGFloat = 44
    private static let closeSpacing: CGFloat = 8
    private static let glassLayout: Bool = { if #available(iOS 26.0, *) { return true }; return false }()

    var onActivate: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onBrowser: (() -> Void)?

    /// The leading browser button belongs to the chat list; the searches inside a chat and in the calls have none.
    private let showsBrowser: Bool
    private(set) var isActive = false
    /// 0 = fully collapsed, 1 = fully expanded (inactive state only).
    private var expansion: CGFloat = 1

    /// The glass container the capsule and the close button share (iOS 26); a plain view before.
    private let group: UIVisualEffectView
    /// The field's capsule: no effect while inactive (the translucent fill shows), the system's glass while active.
    private let capsule = UIVisualEffectView(effect: nil)
    private let fill = UIView()
    private let icon = UIImageView()
    private let label = UILabel()
    let field = UITextField()
    private let browser = UIButton(configuration: PairxGlass.button())
    private let close = UIButton(configuration: PairxGlass.button())

    private static let fillColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.1) : UIColor(white: 0, alpha: 0.06) }
    private static let placeholderColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0x8f / 255, alpha: 1) : UIColor(red: 0x8e / 255, green: 0x8e / 255, blue: 0x93 / 255, alpha: 1) }

    private static func glassEffect() -> UIVisualEffect {
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = true
            return effect
        }
        return UIBlurEffect(style: .systemThinMaterial)
    }

    init(showsBrowser: Bool = true) {
        self.showsBrowser = showsBrowser
        if #available(iOS 26.0, *) { group = UIVisualEffectView(effect: UIGlassContainerEffect()) }
        else { group = UIVisualEffectView(effect: nil) }
        super.init(frame: .zero)
        addSubview(group)

        capsule.layer.cornerCurve = .continuous
        fill.backgroundColor = Self.fillColor
        fill.isUserInteractionEnabled = false
        let content = capsule.contentView
        content.addSubview(fill)

        icon.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        icon.tintColor = Self.placeholderColor
        icon.contentMode = .center
        label.text = Strings.ChatList.search
        label.font = .systemFont(ofSize: 17)
        label.textColor = Self.placeholderColor
        content.addSubview(icon)
        content.addSubview(label)

        field.font = .systemFont(ofSize: 17)
        field.textColor = .pairxText
        field.tintColor = .pairxAccent
        field.clearButtonMode = .always
        field.returnKeyType = .search
        field.enablesReturnKeyAutomatically = false
        field.autocorrectionType = .no
        // As the system's search fields (SystemSearchField): «sa» stays «sa», not a sentence's «Sa».
        field.autocapitalizationType = .none
        field.delegate = self
        field.alpha = 0
        field.isUserInteractionEnabled = false
        field.accessibilityLabel = Strings.ChatList.search
        field.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        content.addSubview(field)
        group.contentView.addSubview(capsule)

        // Symmetric leading glass button for the built-in browser, sharing the same glass container as the field and close.
        browser.configuration?.image = PairxGlyph.browser.image(side: 21)
        browser.configuration?.baseForegroundColor = .pairxText
        browser.accessibilityLabel = Strings.Browser.title
        browser.addAction(UIAction { [weak self] _ in self?.onBrowser?() }, for: .touchUpInside)
        if showsBrowser { group.contentView.addSubview(browser) }

        // The system's glass button, as the round buttons of the chat's header and of the composer.
        close.configuration?.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        close.configuration?.baseForegroundColor = .pairxText
        close.accessibilityLabel = Strings.ChatList.closeSearch
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        group.contentView.addSubview(close)

        capsule.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(capsuleTapped)))
        capsule.isAccessibilityElement = true
        capsule.accessibilityLabel = Strings.ChatList.search
        capsule.accessibilityTraits = .searchField
        applyLayout()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Expansion follows the list offset; ignored while active.
    func setExpansion(_ value: CGFloat) {
        let value = max(0, min(1, value))
        guard abs(value - expansion) > 0.0001 else { return }
        expansion = value
        if !isActive { applyLayout() }
    }

    /// Call inside an animation block: the capsule, the loupe and the close button move together.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if !active { field.text = "" }
        field.isUserInteractionEnabled = active
        capsule.isAccessibilityElement = !active
        applyLayout()
    }

    func focus() { field.becomeFirstResponder() }
    func blur() { field.resignFirstResponder() }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyLayout()
    }

    private func applyLayout() {
        let width = bounds.width
        guard width > 0 else { return }
        group.frame = bounds
        let sideAction = Self.closeSize + Self.closeSpacing
        let leading = isActive && showsBrowser ? sideAction : 0
        let trailing = isActive ? sideAction : 0
        let capsuleX = Self.sideInset + leading
        let capsuleWidth = max(0, width - Self.sideInset * 2 - leading - trailing)
        let height = isActive ? Self.height : Self.height * expansion
        capsule.frame = CGRect(x: capsuleX, y: Self.height - height, width: capsuleWidth, height: height)
        // Active on iOS 26: the system shapes the glass, and nothing clips it, so its light and swell show. Inactive,
        // the capsule clips the loupe and the label as it collapses with the list.
        let shaped = isActive && Self.glassLayout
        capsule.clipsToBounds = !shaped
        capsule.layer.cornerRadius = shaped ? 0 : height / 2
        if #available(iOS 26.0, *) { capsule.cornerConfiguration = .capsule() }
        if (capsule.effect != nil) != isActive { capsule.effect = isActive ? Self.glassEffect() : nil }
        fill.frame = capsule.bounds
        // The fill goes over the capsule's last 16 pt, the loupe and the label over its first 14 pt.
        fill.alpha = isActive ? 0 : min(1, height / 16)

        var inner = isActive ? 1 : max(0, height - (Self.height - 14)) / 14
        if inner > 0.9999 { inner = 1 } else if inner < 0.0001 { inner = 0 }
        let spacing: CGFloat = isActive ? 2 : 4
        let iconSize = CGSize(width: 20, height: 20)
        let labelSize = label.sizeThatFits(CGSize(width: capsuleWidth, height: Self.height))
        let iconX = isActive ? 8 : floor((capsuleWidth - (iconSize.width + spacing + labelSize.width)) / 2)
        icon.frame = CGRect(x: iconX, y: floor((height - iconSize.height) / 2), width: iconSize.width, height: iconSize.height)
        let labelX = iconX + iconSize.width + spacing
        label.frame = CGRect(x: labelX, y: floor((height - labelSize.height) / 2) + 1, width: labelSize.width, height: labelSize.height)
        icon.alpha = inner
        label.alpha = inner * ((field.text ?? "").isEmpty ? 1 : 0)
        field.frame = CGRect(x: labelX, y: 0, width: max(1, capsuleWidth - labelX - 4), height: height)
        field.alpha = isActive ? 1 : 0

        // The browser button slides in from beyond the leading edge, mirroring the close button on the trailing edge.
        let browserFrame = CGRect(x: Self.sideInset, y: 0, width: Self.closeSize, height: Self.closeSize)
        browser.bounds = CGRect(origin: .zero, size: browserFrame.size)
        browser.center = CGPoint(x: browserFrame.midX - (isActive ? 0 : Self.closeSize + Self.sideInset), y: browserFrame.midY)
        browser.transform = isActive ? .identity : CGAffineTransform(scaleX: 0.5, y: 0.5)
        browser.alpha = isActive ? 1 : 0

        // The close button slides in from beyond the trailing edge, growing from half its size; in the shared glass
        // container it comes out of the field's glass and goes back into it.
        let closeFrame = CGRect(x: width - Self.sideInset - Self.closeSize, y: 0, width: Self.closeSize, height: Self.closeSize)
        close.bounds = CGRect(origin: .zero, size: closeFrame.size)
        close.center = CGPoint(x: closeFrame.midX + (isActive ? 0 : Self.closeSize + Self.sideInset), y: closeFrame.midY)
        close.transform = isActive ? .identity : CGAffineTransform(scaleX: 0.5, y: 0.5)
        close.alpha = isActive ? 1 : 0
    }

    // Touches outside the capsule and its leading/trailing buttons reach the list below.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        capsule.frame.contains(point) || (isActive && ((showsBrowser && browser.frame.contains(point)) || close.frame.contains(point)))
    }

    @objc private func capsuleTapped() {
        if isActive { focus() } else if expansion > 0.5 { onActivate?() }
    }
    @objc private func textChanged() {
        label.alpha = (field.text ?? "").isEmpty ? 1 : 0
        onChange?(String((field.text ?? "").prefix(128)))
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); return true }
    func textFieldShouldClear(_ textField: UITextField) -> Bool {
        DispatchQueue.main.async { [weak self] in self?.textChanged() }
        return true
    }
}
