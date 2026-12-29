import SwiftUI
import UIKit

// MARK: - Glass over photos and video

/// The controls of stories, the story camera and editor, and mini-apps: the same Liquid Glass as the system Camera and
/// Photos (iOS 26), a blurred backing before it. Symbols and titles are white over media.
extension PairxGlass {
    /// The material of a round control or a capsule.
    static func control(foreground: UIColor = .white) -> UIButton.Configuration {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else {
            config = .plain()
            config.background.customView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        }
        config.cornerStyle = .capsule
        config.baseForegroundColor = foreground
        return config
    }

    /// The main action of a screen («Далее», «Открыть»): tinted glass, a filled capsule before iOS 26.
    static func prominent(tint: UIColor, foreground: UIColor = .white) -> UIButton.Configuration {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .prominentGlass() } else { config = .filled() }
        config.cornerStyle = .capsule
        config.baseBackgroundColor = tint
        config.baseForegroundColor = foreground
        return config
    }

    static func symbol(_ name: String, pointSize: CGFloat = 17, weight: UIImage.SymbolWeight = .semibold) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    }

    /// The outline face of «Стикеры», as light as «Aa» and the paperclip beside it: the symbols of iOS 26 draw
    /// `face.smiling` as a filled disc and `face.smiling.inverse` as the outline, the other way round before.
    static var stickerSymbol: String {
        if #available(iOS 26.0, *) { return "face.smiling.inverse" }
        return "face.smiling"
    }

    /// A round glass button with a symbol.
    static func circle(_ name: String, label: String, pointSize: CGFloat = 17, foreground: UIColor = .white) -> GlassMenuButton {
        var config = control(foreground: foreground)
        config.image = symbol(name, pointSize: pointSize)
        let button = GlassMenuButton(configuration: config)
        button.accessibilityLabel = label
        return button
    }

    /// A glass backing for a panel or a field: glass on iOS 26, a dark blur before.
    static func backing(interactive: Bool = false) -> UIVisualEffectView {
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = interactive
            return UIVisualEffectView(effect: effect)
        }
        return UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    }
}

/// A button that says when its menu opens and closes, so a playing story can wait under the menu.
final class GlassMenuButton: UIButton {
    var onMenu: ((Bool) -> Void)?

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        onMenu?(true)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        onMenu?(false)
    }
}

/// «Подготовка…» over the whole screen: a dim and a glass card with a spinner, which takes the touches meanwhile.
final class GlassProgressOverlay: UIView {
    private let card = PairxGlass.backing()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.4)
        card.clipsToBounds = true
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        addSubview(card)
        spinner.color = .white
        spinner.startAnimating()
        label.textColor = .white
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textAlignment = .center
        label.numberOfLines = 2
        for v in [spinner, label] { card.contentView.addSubview(v) }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    var text: String? {
        get { label.text }
        set { label.text = newValue; setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = min(bounds.width - 80, max(180, label.sizeThatFits(CGSize(width: bounds.width - 120, height: 60)).width + 40))
        card.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.midY - 50, width: width, height: 100)
        spinner.center = CGPoint(x: width / 2, y: 34)
        label.frame = CGRect(x: 16, y: 54, width: width - 32, height: 36)
    }
}

/// A text label on glass: the short notices of the story viewer and mini-apps.
final class GlassToast: UIView {
    let label = UILabel()
    private let backing = PairxGlass.backing()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backing.clipsToBounds = true
        backing.layer.cornerCurve = .continuous
        addSubview(backing)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 2
        backing.contentView.addSubview(label)
        alpha = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    var text: String? {
        get { label.text }
        set { label.text = newValue; setNeedsLayout() }
    }

    /// The width it needs, up to `limit`.
    func fittingWidth(_ limit: CGFloat) -> CGFloat {
        min(limit, label.sizeThatFits(CGSize(width: limit - 32, height: 40)).width + 32)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backing.frame = bounds
        backing.layer.cornerRadius = bounds.height / 2
        label.frame = bounds.insetBy(dx: 16, dy: 0)
    }
}

extension View {
    /// Sheets over a story are opaque: a half-height glass sheet turns light over a bright picture while
    /// its text stays white.
    func storySheetBackground() -> some View {
        background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    /// A sheet opened from a story sheet keeps that sheet's theme: SwiftUI gives a nested sheet the system's own, and
    /// over the dark editor «Упоминание» opened light.
    func storyScheme(_ scheme: ColorScheme) -> some View {
        environment(\.colorScheme, scheme).preferredColorScheme(scheme)
    }

    /// The close of a sheet that only picks, as the glass ✕ of the system sheets: the same in every story sheet.
    func storyCloseButton(_ action: @escaping () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(action: action) { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close)
            }
        }
    }
}

extension View {
    /// The glass under an action tile of a page (a group's «Звук», «Добавить»), as the person's profile draws its
    /// actions: Liquid Glass on iOS 26, the surface before it.
    @ViewBuilder func glassTile(cornerRadius: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) { glassEffect(.regular.interactive(), in: shape).contentShape(shape) }
        else { background(Color(uiColor: .pairxSurface), in: shape).contentShape(shape) }
    }

    /// A button inside a `List` row: glass there casts its shadow in the row's rectangle and is cut at its edges, so a
    /// row takes the system's tinted fill (the brand blue with white text when prominent).
    @ViewBuilder func rowButton(prominent: Bool = false, shape: ButtonBorderShape = .capsule) -> some View {
        if prominent { foregroundStyle(Color.friendsOnAccentFill).buttonStyle(.borderedProminent).buttonBorderShape(shape).tint(.friendsAccentFill) }
        else { buttonStyle(.bordered).buttonBorderShape(shape) }
    }

    /// A round control inside a `List` row (decline, cancel): a quiet fill instead of glass, whose shadow the row cuts.
    func rowCircle() -> some View {
        foregroundStyle(Color(uiColor: .label)).background(Color(uiColor: .tertiarySystemFill), in: Circle())
    }

    /// A system button in the iOS 26 way: glass (tinted with the brand blue and white text when prominent), the
    /// bordered styles before iOS 26. The size stays the caller's, unlike `appButton`.
    @ViewBuilder func glassButton(prominent: Bool = false, shape: ButtonBorderShape = .capsule) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { foregroundStyle(Color.friendsOnAccentFill).buttonStyle(.glassProminent).buttonBorderShape(shape).tint(.friendsAccentFill) }
            else { buttonStyle(.glass).buttonBorderShape(shape) }
        } else if prominent { foregroundStyle(Color.friendsOnAccentFill).buttonStyle(.borderedProminent).buttonBorderShape(shape).tint(.friendsAccentFill) }
        else { buttonStyle(.bordered).buttonBorderShape(shape) }
    }
}

/// The toolbar action that commits a sheet («Готово», «Создать», «Сохранить»): on iOS 26 the brand-blue prominent glass of
/// UIKit's `.done` items (the folder editor, the list's «Готово»), bold text before it. A «Готово» that only closes stays
/// plain.
struct CommitButton: View {
    private let title: String
    private let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    var body: some View {
        if #available(iOS 26.0, *) {
            // White set on the text itself: the toolbar paints a button's own foreground style black on the blue.
            // Off, the glass loses the blue, and white would not be seen on it in the light theme.
            Button(action: action) { Text(title).foregroundStyle(enabled ? Color.friendsOnAccentFill : .friendsMuted) }.buttonStyle(.glassProminent).tint(.friendsAccentFill)
        } else {
            Button(title, action: action).bold()
        }
    }
}
