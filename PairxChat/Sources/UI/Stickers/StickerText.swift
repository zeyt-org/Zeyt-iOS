import SwiftUI
import UIKit

/// Text on a sticker: what it says, its colour (an index of the editor's colours) and how it stands out.
struct StickerText: Equatable {
    enum Style: String, CaseIterable { case outline, fill, plain }
    var string: String
    var color: Int
    var style: Style

    static let colors: [UIColor] = [.white, .black, .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple]
    var uiColor: UIColor { Self.colors[max(0, min(color, Self.colors.count - 1))] }
}

/// Text on a sticker. The outline is drawn first and the letters over it, so letters whose strokes overlap stay clean.
final class StickerTextView: UIView {
    var value: StickerText { didSet { apply() } }
    private var text = NSAttributedString()
    private var edge: NSAttributedString?
    private static let font = UIFont.systemFont(ofSize: 34, weight: .heavy)
    private static let padding = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)

    init(value: StickerText) {
        self.value = value
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        apply()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func apply() {
        let color = value.uiColor
        let light = color.isLight
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
        var attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .paragraphStyle: paragraph]
        edge = nil
        switch value.style {
        case .outline:
            attributes[.foregroundColor] = color
            var stroke = attributes
            stroke[.strokeColor] = light ? UIColor.black : UIColor.white
            stroke[.strokeWidth] = 14
            edge = NSAttributedString(string: value.string, attributes: stroke)
            backgroundColor = .clear
        case .fill:
            attributes[.foregroundColor] = light ? UIColor.black : UIColor.white
            backgroundColor = color
        case .plain:
            attributes[.foregroundColor] = color
            backgroundColor = .clear
        }
        text = NSAttributedString(string: value.string, attributes: attributes)
        let size = text.boundingRect(with: CGSize(width: 260, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil).size
        let center = self.center, transform = self.transform
        self.transform = .identity
        bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + Self.padding.left + Self.padding.right, height: ceil(size.height) + Self.padding.top + Self.padding.bottom)
        self.center = center
        self.transform = transform
        accessibilityLabel = value.string
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let box = bounds.inset(by: Self.padding)
        edge?.draw(with: box, options: [.usesLineFragmentOrigin], context: nil)
        text.draw(with: box, options: [.usesLineFragmentOrigin], context: nil)
    }
}

private extension UIColor {
    var isLight: Bool {
        var white: CGFloat = 0
        if getWhite(&white, alpha: nil) { return white > 0.6 }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: nil)
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.6
    }
}

/// Writing the text of a sticker: the words as they will look, big colour dots and three styles.
struct StickerTextSheet: View {
    @State var value: StickerText
    let done: (StickerText?) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                TextField(Strings.Sticker.yourText, text: $value.string, axis: .vertical)
                    .font(.system(size: 30, weight: .heavy)).multilineTextAlignment(.center).lineLimit(1...3)
                    .foregroundStyle(Color(uiColor: value.style == .fill ? (value.uiColor.isLightColor ? .black : .white) : value.uiColor))
                    .padding(.vertical, 14).padding(.horizontal, 18)
                    .background(value.style == .fill ? Color(uiColor: value.uiColor) : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: StickerStyle.tileRadius, style: .continuous))
                    .focused($focused)
                HStack(spacing: 0) {
                    ForEach(StickerText.colors.indices, id: \.self) { index in
                        Button { value.color = index } label: {
                            Circle().fill(Color(uiColor: StickerText.colors[index])).frame(width: 32, height: 32)
                                .overlay(Circle().stroke(Color.white, lineWidth: value.color == index ? 3 : 1).padding(value.color == index ? -4 : 0))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.plain)
                            .accessibilityLabel(Strings.Story.colorNumber(index + 1)).accessibilityAddTraits(value.color == index ? .isSelected : [])
                    }
                }
                Picker(Strings.Sticker.style, selection: $value.style) {
                    Text(Strings.Sticker.styleOutline).tag(StickerText.Style.outline)
                    Text(Strings.Story.styleFilled).tag(StickerText.Style.fill)
                    Text(Strings.Sticker.stylePlain).tag(StickerText.Style.plain)
                }.pickerStyle(.segmented)
                Spacer(minLength: 0)
                StickerPrimaryButton(title: Strings.Common.done) { done(value) }
                    .disabled(value.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(StickerStyle.gutter)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(Strings.Story.text).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { done(nil) } } }
            .onAppear { focused = true }
        }
        .presentationBackground(Color.black)
    }
}

extension UIColor {
    /// Light enough that dark text goes on it.
    var isLightColor: Bool { isLight }
}
