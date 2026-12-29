import SwiftUI
import UIKit

/// One look for every sticker screen: a brand-blue capsule for the one thing to
/// do next, a quiet capsule beside it, round glass buttons in the bars, rounded tiles for choices, an 8/16/24 grid.
enum StickerStyle {
    static let buttonHeight: CGFloat = 52
    static let tileRadius: CGFloat = 18
    static let gutter: CGFloat = 16
}

/// The one action a screen leads to: «Дальше», «Добавить стикер», «Отправить в чат».
struct StickerPrimaryButton: View {
    let title: String
    var symbol: String?
    var busy = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(Color.friendsOnAccentFill) } else {
                    if let symbol { Image(systemName: symbol).font(.body.weight(.semibold)) }
                    Text(title).font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(Color.friendsOnAccentFill)
            .frame(maxWidth: .infinity, minHeight: StickerStyle.buttonHeight)
            .background(Color.friendsAccentFill.opacity(enabled ? 1 : 0.4), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(StickerPressStyle())
        .disabled(busy)
    }
}

/// A second choice beside the main one: the screen's surface, the label in the text colour (red when it takes away).
struct StickerSecondaryButton: View {
    let title: String
    var symbol: String?
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.body.weight(.semibold)) }
                Text(title).font(.body.weight(.semibold))
            }
            .foregroundStyle(destructive ? Color.red : Color(uiColor: .pairxText))
            .frame(maxWidth: .infinity, minHeight: StickerStyle.buttonHeight)
            .background(Color(uiColor: .pairxSurface), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(StickerPressStyle())
    }
}

/// Pressed buttons shrink a little, as the system's do.
struct StickerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

/// «Шаг 2 из 3» over the step's name.
struct StickerStepTitle: View {
    let step: Int
    let total: Int
    let title: String
    var body: some View {
        VStack(spacing: 1) {
            Text(Strings.Sticker.step(step, total)).font(.caption.weight(.medium)).foregroundStyle(Color(uiColor: .pairxMuted))
            Text(title).font(.headline)
        }.accessibilityElement(children: .combine)
    }
}

/// The UIKit pieces of the same look, for the editor (always dark, as a camera is).
enum StickerKit {
    static var accent: UIColor { .pairxAccentFill }

    /// The app's filled main button.
    static func primary(_ title: String, symbol: String? = nil) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = accent
        config.baseForegroundColor = .pairxOnAccentFill
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        if let symbol {
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
            config.imagePlacement = .trailing
            config.imagePadding = 6
        }
        let button = UIButton(configuration: config)
        button.heightAnchor.constraint(equalToConstant: StickerStyle.buttonHeight).isActive = true
        return button
    }

    /// A round glass button of 44 pt for the bars: close, back, undo.
    static func circle(_ symbol: String, label: String) -> UIButton {
        // The app's glass circle, its symbol in the middle: no insets of a plain button pushing it aside, and the size
        // is the frame the screens place it in (a size constraint as well fought those frames).
        var config = PairxGlass.button(fallback: UIColor.white.withAlphaComponent(0.14))
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        config.baseForegroundColor = .white
        config.contentInsets = .zero
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        return button
    }

    /// A choice tile: a big symbol in a rounded square, its name under it. Selected tiles take the brand colour.
    static func tile(_ title: String, symbol: String) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .medium))
        config.imagePlacement = .top
        config.imagePadding = 8
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]))
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 4, bottom: 12, trailing: 4)
        config.background.cornerRadius = StickerStyle.tileRadius
        config.background.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        let button = UIButton(configuration: config)
        button.accessibilityLabel = title
        return button
    }

    static func select(_ tile: UIButton, _ on: Bool) {
        tile.configuration?.baseForegroundColor = on ? .pairxOnAccentFill : .white
        tile.configuration?.background.backgroundColor = on ? accent : UIColor.white.withAlphaComponent(0.1)
        tile.configuration?.background.strokeColor = on ? UIColor.white.withAlphaComponent(0.35) : .clear
        tile.configuration?.background.strokeWidth = on ? 1 : 0
        tile.accessibilityTraits = on ? [.button, .selected] : .button
    }
}
