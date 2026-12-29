import UIKit
import Photos
import UniformTypeIdentifiers

/// Controls over the photo, laid out: back, «N из M» and «⋯» on top;
/// the caption, a share button, the author with the date and a delete button at the bottom.
final class PhotoViewerChrome: UIView {
    var onBack: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Built when a menu opens, so it always describes the photo on screen.
    var moreMenu: (() -> [UIMenuElement])?
    var shareMenu: (() -> [UIMenuElement])?

    private let topShade = CAGradientLayer()
    private let bottomShade = CAGradientLayer()
    private let back = PhotoViewerChrome.roundButton("chevron.left", label: Strings.Common.back)
    private let more = PhotoViewerChrome.roundButton("ellipsis", label: Strings.Photo.more)
    private let share = PhotoViewerChrome.roundButton("arrowshape.turn.up.right", label: Strings.Photo.forwardOrShare)
    private let delete = PhotoViewerChrome.roundButton("trash", label: Strings.Common.delete)
    private let title = UILabel()
    private let author = UILabel()
    private let date = UILabel()
    private let caption = UILabel()
    /// Where the bottom controls begin; notices appear above it.
    private(set) var bottomTop: CGFloat = 0
    /// The delete confirmation points at this button.
    var deleteAnchor: UIView { delete }

    static let buttonSize: CGFloat = 44
    private static let margin: CGFloat = 16
    private static let barHeight: CGFloat = 54

    override init(frame: CGRect) {
        super.init(frame: frame)
        for shade in [topShade, bottomShade] { layer.addSublayer(shade) }
        topShade.colors = [UIColor(white: 0, alpha: 0.55).cgColor, UIColor(white: 0, alpha: 0).cgColor]
        bottomShade.colors = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.7).cgColor]
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        author.font = .systemFont(ofSize: 16, weight: .semibold)
        date.font = .systemFont(ofSize: 13)
        caption.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16), maximumPointSize: 28); caption.numberOfLines = 8; caption.lineBreakMode = .byTruncatingTail
        for label in [title, author, date, caption] {
            label.textColor = .white; label.isUserInteractionEnabled = false
            addSubview(label)
        }
        for label in [title, author, date] { label.textAlignment = .center; label.lineBreakMode = .byTruncatingTail }
        date.textColor = UIColor(white: 1, alpha: 0.75)
        for button in [back, more, share, delete] { addSubview(button) }
        back.addAction(UIAction { [weak self] _ in self?.onBack?() }, for: .touchUpInside)
        delete.addAction(UIAction { [weak self] _ in self?.onDelete?() }, for: .touchUpInside)
        more.showsMenuAsPrimaryAction = true
        more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.moreMenu?() ?? []) }])
        share.showsMenuAsPrimaryAction = true
        share.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.shareMenu?() ?? []) }])
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func roundButton(_ symbol: String, label: String) -> UIButton {
        let button = UIButton(type: .system)
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) { configuration = .glass() }
        else { configuration = .filled(); configuration.baseBackgroundColor = UIColor(white: 0.16, alpha: 0.72) }
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        button.configuration = configuration
        button.accessibilityLabel = label
        return button
    }

    func configure(title: String, item: PhotoViewerItem, canDelete: Bool) {
        configure(title: title, author: item.author, date: item.dateText, caption: item.caption, canDelete: canDelete)
    }
    /// The same controls from their parts.
    func configure(title: String, author: String, date: String, caption: String, canDelete: Bool) {
        self.title.text = title
        self.author.text = author; self.date.text = date
        self.caption.text = caption; self.caption.isHidden = caption.isEmpty
        delete.isHidden = !canDelete
        setNeedsLayout()
    }

    /// Only the buttons take touches; everything else belongs to the photo underneath.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = Self.buttonSize, margin = Self.margin, safe = safeAreaInsets
        let top = safe.top + 2
        back.frame = CGRect(x: margin, y: top, width: size, height: size)
        more.frame = CGRect(x: bounds.width - margin - size, y: top, width: size, height: size)
        title.frame = CGRect(x: back.frame.maxX + 8, y: top, width: max(0, more.frame.minX - back.frame.maxX - 16), height: size)
        let barTop = bounds.height - safe.bottom - Self.barHeight
        let buttonY = barTop + (Self.barHeight - size) / 2
        share.frame = CGRect(x: margin, y: buttonY, width: size, height: size)
        delete.frame = CGRect(x: bounds.width - margin - size, y: buttonY, width: size, height: size)
        let centre = CGRect(x: share.frame.maxX + 8, y: barTop, width: max(0, delete.frame.minX - share.frame.maxX - 16), height: Self.barHeight)
        author.frame = CGRect(x: centre.minX, y: centre.minY + 7, width: centre.width, height: 21)
        date.frame = CGRect(x: centre.minX, y: author.frame.maxY, width: centre.width, height: 18)
        var shadeTop = barTop - 40
        bottomTop = barTop
        if !caption.isHidden {
            let width = bounds.width - margin * 2
            let height = ceil(caption.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            caption.frame = CGRect(x: margin, y: barTop - 8 - height, width: width, height: height)
            shadeTop = caption.frame.minY - 48
            bottomTop = caption.frame.minY
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        topShade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + size + 36)
        bottomShade.frame = CGRect(x: 0, y: shadeTop, width: bounds.width, height: bounds.height - shadeTop)
        CATransaction.commit()
    }
}

/// A short confirmation over the content («Фото сохранено»).
final class PhotoToast: UIView {
    private static let tag = 0x50544f41
    static func show(_ text: String, symbol: String, in host: UIView, above inset: CGFloat) {
        host.viewWithTag(tag)?.removeFromSuperview()
        let toast = PhotoToast(text: text, symbol: symbol)
        toast.tag = tag
        host.addSubview(toast)
        let width = min(host.bounds.width - 32, 420)
        let height = max(48, toast.label.sizeThatFits(CGSize(width: width - 60, height: .greatestFiniteMagnitude)).height + 24)
        toast.frame = CGRect(x: (host.bounds.width - width) / 2, y: host.bounds.height - inset - height, width: width, height: height)
        toast.alpha = 0; toast.transform = CGAffineTransform(translationX: 0, y: 14).scaledBy(x: 0.94, y: 0.94)
        // It comes up with a little spring, its mark plays as it lands (ChatMotion.swift), it sinks away as it goes.
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4) { toast.alpha = 1; toast.transform = .identity } completion: { _ in
            UIView.animate(withDuration: 0.25, delay: 2.2, options: .curveEaseIn) {
                toast.alpha = 0; toast.transform = CGAffineTransform(translationX: 0, y: 6).scaledBy(x: 0.97, y: 0.97)
            } completion: { _ in toast.removeFromSuperview() }
        }
        toast.layoutIfNeeded()
        toast.mark.play()
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private let label = UILabel()
    /// Glass like the rest of the chat's floating controls (iOS 26), a dark material before. Its ink follows the theme
    /// it is shown in: dark over the light chat, white over the photo viewer, which is always dark.
    private let blur: UIVisualEffectView = {
        if #available(iOS 26.0, *) { return UIVisualEffectView(effect: UIGlassEffect()) }
        return UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
    }()
    private let mark: ToastMarkView
    private init(text: String, symbol: String) {
        let ink: UIColor = PairxGlass.available ? .label : .white
        mark = ToastMarkView(symbol: symbol, tint: ink)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        blur.layer.cornerRadius = 22; blur.layer.cornerCurve = .continuous; blur.clipsToBounds = true
        label.text = text; label.textColor = ink; label.font = .systemFont(ofSize: 15); label.numberOfLines = 2
        for view in [blur, mark, label] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        blur.frame = bounds
        // A capsule while it is one line, as the other glass notices; a rounded card when the text wraps.
        blur.layer.cornerRadius = min(22, bounds.height / 2)
        mark.frame = CGRect(x: 14, y: 0, width: 28, height: bounds.height)
        label.frame = CGRect(x: 50, y: 0, width: max(0, bounds.width - 64), height: bounds.height)
    }
}

/// Leaves the app only through the system: the photo library (add-only access), the pasteboard and the share sheet.
enum PhotoExport {
    enum SaveResult { case saved, denied, failed }

    /// Stores the original file, so the copy in Photos is what the sender sent.
    static func save(_ data: Data) async -> SaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return .saved
        } catch { return .failed }
    }

    /// A downloaded chat video to the photo library.
    static func saveVideo(_ file: URL) async -> SaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: nil)
            }
            return .saved
        } catch { return .failed }
    }

    /// The original JPEG goes to the pasteboard, not a re-encoded bitmap.
    static func copy(_ data: Data) { UIPasteboard.general.setData(data, forPasteboardType: UTType.jpeg.identifier) }

    /// A protected temporary copy for the share sheet; the caller removes its folder afterwards.
    static func temporaryFile(_ data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-photo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent(Strings.Photo.fileName)
        do { try data.write(to: file, options: [.atomic, .completeFileProtection]) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        return file
    }

    static func notice(for result: SaveResult, video: Bool = false) -> (text: String, symbol: String) {
        switch result {
        case .saved: return (video ? Strings.Media.videoSaved : Strings.Photo.saved, "square.and.arrow.down")
        case .denied: return (Strings.Photo.allowSaving, "exclamationmark.triangle")
        case .failed: return (video ? Strings.Media.saveVideoFailed : Strings.Story.photoSaveFailed, "exclamationmark.triangle")
        }
    }
}
