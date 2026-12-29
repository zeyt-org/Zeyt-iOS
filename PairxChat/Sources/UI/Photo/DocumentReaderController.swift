import UIKit
import PDFKit
import WebKit
import QuickLook
import UniformTypeIdentifiers

/// A downloaded chat file as a page of the app, in its theme: it is pushed over the chat and goes back with the same
/// swipe. What it shows depends on the file (DocumentKind):
/// - a PDF scrolls page after page, with the page on screen in a badge and the system's search;
/// - plain text and sources are the reader's own text, whose size «⋯» changes; Word, Excel, PowerPoint and RTF are laid
///   out by the system's web view; both search the same way;
/// - what the system can preview (audio, a video sent as a file, a contact card…) is its preview;
/// - anything else is a card with the file and the ways out of the app.
/// Its controls are the navigation controller's own bar, as on every page over the chat (SystemNavigationBar).
final class DocumentReaderController: UIViewController, WKNavigationDelegate, QLPreviewControllerDataSource {
    struct Actions {
        /// To another chat, through the chat's own forward; nil hides it (a profile opened outside the chat).
        var forward: (() -> Void)?
        /// Scrolls the chat to the message once the reader has gone.
        var showInChat: (() -> Void)?
        /// «Редактировать в Zeyt» (Zeyt Docs): the quiet line under the bar «Это файл Word. Чтобы править,
        /// создайте копию в Zeyt» with it as its action. nil — no line (chats, a file of «Просмотр» only).
        var editInZeyt: ((DocumentReaderController) -> Void)?
        /// Zeyt Docs' Word view: the paper stays white, all around it follows the app's theme — the bar's
        /// glass, the Word line and the field the sheet lies on. False — as the chat's reader: white all over.
        var themedAround = false
    }

    private enum Content {
        case pdf(PDFView)
        case web(WKWebView, text: Bool)
        case preview(QLPreviewController)
        case card
    }

    private let file: URL
    /// The name the message gives the file; the file on disk may be named otherwise (a demo file carries its id).
    private let name: String
    private let author: String
    private let actions: Actions
    /// The look of the page — its background, the clock's ink, the glass: the app's theme for text and the card; for a
    /// document that brings its own paper, the paper's. An office document is white; a PDF is as light or as dark as
    /// its first page (slides on a dark ground are common), so the frame around the pages and the clock agree with it.
    private var dark: Bool
    private var palette: PairxChatPalette
    private let size: Int64
    private var content = Content.card
    private var contentController: UIViewController?
    /// Opened without a navigation stack to push onto: a cross closes it.
    private var closes = false

    private let titleButton = UIButton(configuration: PairxGlass.button())
    private lazy var search: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak self] _ in self?.find() })
        item.accessibilityLabel = Strings.Document.find
        return item
    }()
    private lazy var more: UIBarButtonItem = {
        let menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.moreItems() ?? []) }])
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu)
        item.accessibilityLabel = Strings.Photo.more
        return item
    }()
    /// The Word line under the bar: it cannot be closed — it says why there is no keyboard —
    /// and only steps aside while the page scrolls down.
    private let wordLine = UIView()
    private let edit = UIButton(configuration: .plain())
    private let wordWords = UILabel()
    /// While the copy is made the action is «Отмена»: what it stops.
    private var cancelMaking: (() -> Void)?
    private let badge = ReaderBadge()
    private var lineHidden = false
    /// The PDF stands at its top under the bar and is the reader's to move from here (viewDidAppear).
    private var pdfPlaced = false
    private var offsetObservation: NSKeyValueObservation?
    private var pageObserver: NSObjectProtocol?
    /// How far the page has gone one way since it last turned: the Word line follows a real scroll, not a tremble.
    private var travel: CGFloat = 0
    /// A copy under the message's name, made when the file on disk is named otherwise; removed with the reader.
    private var namedCopy: URL?

    /// The page this close to its start still counts as being at it (`scrolled`).
    private static let startReach: CGFloat = 54
    private static let textSizes = [85, 100, 115, 130, 150, 175, 200]
    private static let textSizeKey = "pairx.reader.text_size"
    private var textSize: Int {
        get { let stored = UserDefaults.standard.integer(forKey: Self.textSizeKey); return Self.textSizes.contains(stored) ? stored : 100 }
        set { UserDefaults.standard.set(newValue, forKey: Self.textSizeKey) }
    }

    init(file: URL, name: String? = nil, author: String, dark: Bool, actions: Actions) {
        self.file = file; self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? file.lastPathComponent
        self.author = author; self.dark = dark; self.actions = actions
        palette = .resolved(dark: dark)
        size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
        if let namedCopy { try? FileManager.default.removeItem(at: namedCopy.deletingLastPathComponent()) }
    }

    /// Over the chat as its page, or full screen where there is no stack to push onto.
    func show(from host: UIViewController) {
        host.view.endEditing(true)
        if let navigation = host.navigationController {
            navigation.pushViewController(self, animated: true)
        } else {
            closes = true
            // In a stack of its own, for the same system bar.
            let stack = UINavigationController(rootViewController: self)
            stack.modalPresentationStyle = .fullScreen
            host.present(stack, animated: true)
        }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { clockOverDark ?? dark ? .lightContent : .darkContent }
    /// What a PDF has under the clock right now, when its pages differ: a deck may open on a white title page and go on
    /// in dark slides. The glass and what is on it follow the page by themselves; the clock is told (`followClock`).
    private var clockOverDark: Bool? { didSet { if clockOverDark != oldValue { styleBar() } } }
    /// The bar and the clock in the look of what is under them, not in the app's theme: a white page in the dark theme has
    /// dark buttons. The bar is the stack's, so the page before gets it back as it was (viewWillDisappear).
    private func styleBar() {
        guard let navigation = navigationController, navigation.topViewController === self else { return }
        navigation.navigationBar.overrideUserInterfaceStyle = clockOverDark ?? dark ? .dark : .light
        StatusBarOwner.take(self)
    }
    private var pageDarkness: [Int: Bool] = [:]
    private var pageUnderClock: Int?

    override func viewDidLoad() {
        super.viewDidLoad()
        let made = makeContent()
        switch made {
        case .pdf(let pdf): dark = Self.isDark(pdf.document?.page(at: 0)); palette = .resolved(dark: dark)
        case .web(_, text: false) where actions.themedAround: break
        case .web(_, text: false): dark = false; palette = .resolved(dark: false)
        case .web, .preview, .card: break
        }
        overrideUserInterfaceStyle = dark ? .dark : .light
        view.backgroundColor = palette.background
        install(made)
        setUpBar()
        badge.alpha = 0
        view.addSubview(badge)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        if case .preview = content {
            // The system's preview keeps its own controls inside (a player's, a page counter): under the bar, not behind it.
            place(CGRect(x: 0, y: safe.top + lineHeight, width: view.bounds.width, height: max(0, view.bounds.height - safe.top - lineHeight)))
        } else {
            place(view.bounds)
        }
        // A PDF's scroll takes no safe area of its own: its first page begins under the bar by this inset. The page is
        // taken to its top only while it opens, never while it is being read.
        if case .pdf(let pdf) = content, let scroll = Self.scrollView(in: pdf) {
            let top = safe.top + lineHeight
            if scroll.contentInsetAdjustmentBehavior != .never || scroll.contentInset.top != top || scroll.contentInset.bottom != safe.bottom {
                scroll.contentInsetAdjustmentBehavior = .never
                scroll.contentInset = UIEdgeInsets(top: top, left: 0, bottom: safe.bottom, right: 0)
                scroll.verticalScrollIndicatorInsets = scroll.contentInset
                if !pdfPlaced { scroll.contentOffset.y = -top }
            }
        }
        // The page's top grows by the Word line once it is laid out.
        if contentScroll != nil, let contentController, contentController.additionalSafeAreaInsets.top != lineHeight {
            contentController.additionalSafeAreaInsets.top = lineHeight
        }
        let fitted = badge.sizeThatFits(view.bounds.size)
        badge.frame = CGRect(x: (view.bounds.width - fitted.width) / 2, y: view.bounds.height - safe.bottom - 12 - fitted.height,
                             width: fitted.width, height: fitted.height)
    }

    /// The content's frame, set only when it changes: a PDF view given its frame again — the same one — fits its pages
    /// anew and returns to the top, which pulled a document back to its start each time the controls hid (they no longer do; the Word line still does).
    private func place(_ frame: CGRect) {
        guard let content = contentController?.view, content.frame != frame else { return }
        content.frame = frame
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        SystemNavigationBar.appear(self, animated: animated)
        styleBar()
        yieldToBackSwipe()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.navigationBar.overrideUserInterfaceStyle = .unspecified
        StatusBarOwner.give(self)
        SystemNavigationBar.disappear(self, animated: animated)
        // The search goes with the page: its keyboard is not left up for a page that is no longer there.
        switch content {
        case .pdf(let pdf): pdf.findInteraction.dismissFindNavigator()
        case .web(let web, _): web.findInteraction?.dismissFindNavigator()
        case .preview, .card: break
        }
        view.endEditing(true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pdfPlaced = true
        showPage()
    }

    // MARK: Content

    private func makeContent() -> Content {
        switch DocumentKind.of(name: name, size: size) {
        case .pdf:
            if let document = PDFDocument(url: file), !document.isLocked, document.pageCount > 0 { return .pdf(pdfView(document)) }
        case .text(let monospaced):
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe), let text = DocumentText.decode(data) {
                let web = webView()
                web.loadHTMLString(DocumentText.page(text, monospaced: monospaced, size: textSize, background: Self.css(palette.background),
                                                     ink: Self.css(palette.text)), baseURL: nil)
                return .web(web, text: true)
            }
        case .office:
            let web = webView(paper: true), named = namedFile
            if actions.themedAround { sheet(on: web) }
            Self.loadOfflineDocument(named, in: web)
            return .web(web, text: false)
        case .image, .other:
            break
        }
        return Self.previewable(name) ? .preview(previewController()) : .card
    }

    /// What the system's preview shows as more than an icon: documents, pictures, sound and video. An archive, an
    /// installer or a type the phone does not know is not among them.
    private static func previewable(_ name: String) -> Bool {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension), !type.isDynamic else { return false }
        return type.conforms(to: .content) || type.conforms(to: .audiovisualContent) || type.conforms(to: .usdz)
    }

    /// Looks which page lies under the clock and whether it is a dark one; each page is judged once.
    private func followClock() {
        guard case .pdf(let pdf) = content, let document = pdf.document,
              let page = pdf.page(for: view.convert(CGPoint(x: view.bounds.midX, y: view.safeAreaInsets.top / 2), to: pdf), nearest: true) else { return }
        let index = document.index(for: page)
        guard index != pageUnderClock else { return }
        pageUnderClock = index
        let isDark = pageDarkness[index] ?? Self.isDark(page)
        pageDarkness[index] = isDark
        clockOverDark = isDark
    }

    /// Whether a page is dark on the whole, by a thumbnail of it; a page that cannot be drawn counts as paper.
    private static func isDark(_ page: PDFPage?) -> Bool {
        guard let page, let colour = PairxGlass.averageColor(page.thumbnail(of: CGSize(width: 48, height: 64), for: .mediaBox)) else { return false }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        colour.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue < 0.45
    }

    private func pdfView(_ document: PDFDocument) -> PDFView {
        let view = ReaderPDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.document = document
        view.isFindInteractionEnabled = true
        pageObserver = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPage() }
        }
        return view
    }

    private static var offlineRuleList: WKContentRuleList?

    /// Blocks all external subresource requests (e.g. tracking images inside `.rtf` or Office previews) before loading the local file.
    private static func loadOfflineDocument(_ file: URL, in web: WKWebView) {
        if let ruleList = offlineRuleList {
            web.configuration.userContentController.add(ruleList)
            web.loadFileURL(file, allowingReadAccessTo: file)
            return
        }
        let rules = #"[{"trigger":{"url-filter":"^https?://|^wss?://"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "org.zeyt.reader.offline", encodedContentRuleList: rules) { [weak web] list, _ in
            Task { @MainActor in
                guard let web else { return }
                if let list {
                    Self.offlineRuleList = list
                    web.configuration.userContentController.add(list)
                }
                web.loadFileURL(file, allowingReadAccessTo: file)
            }
        }
    }

    /// `paper` for a document that brings its own black ink and no background: it lies on white in both themes.
    private func webView(paper: Bool = false) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // A file is content to read, never a program: nothing in it runs, and nothing it loads is kept.
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.isOpaque = paper
        web.backgroundColor = paper ? .white : palette.background
        web.scrollView.backgroundColor = web.backgroundColor
        if paper { web.overrideUserInterfaceStyle = .light }
        web.allowsLinkPreview = false
        web.isFindInteractionEnabled = true
        return web
    }

    /// The page as a white sheet on the app's field: the field around it in the theme's background, the
    /// sheet with its own white and margins. The app's own style, added to the page; the page's scripts stay off.
    private func sheet(on web: WKWebView) {
        let field = Self.css(UIColor.appBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)))
        let style = "html{background:\(field)!important;}body{background:#fff!important;margin:12px!important;padding:20px 16px!important;"
            + "border-radius:8px;box-sizing:border-box;min-height:calc(100vh - 24px);}"
        let script = "var s=document.createElement('style');s.textContent='\(style)';document.head.appendChild(s);"
        web.configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                                                           forMainFrameOnly: true, in: .defaultClient))
        web.isOpaque = false
        web.backgroundColor = UIColor.appBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        web.scrollView.backgroundColor = web.backgroundColor
    }

    private func previewController() -> QLPreviewController {
        let preview = QLPreviewController()
        preview.dataSource = self
        return preview
    }

    private func install(_ content: Content) {
        if let old = contentController {
            old.willMove(toParent: nil); old.view.removeFromSuperview(); old.removeFromParent()
        }
        offsetObservation = nil
        self.content = content
        let controller: UIViewController
        var scroll: UIScrollView?
        switch content {
        case .pdf(let pdf):
            controller = UIViewController(); controller.view = pdf
            pdf.backgroundColor = palette.background
            scroll = Self.scrollView(in: pdf)
        case .web(let web, _):
            controller = UIViewController(); controller.view = web
            scroll = web.scrollView
        case .preview(let preview):
            controller = preview
        case .card:
            controller = UIViewController(); controller.view = cardView()
        }
        addChild(controller)
        view.insertSubview(controller.view, at: 0)
        controller.didMove(toParent: self)
        contentController = controller
        offsetObservation = scroll?.observe(\.contentOffset, options: [.old, .new]) { [weak self] scroll, change in
            guard let old = change.oldValue, let new = change.newValue else { return }
            MainActor.assumeIsolated { self?.scrolled(scroll, from: old.y, to: new.y) }
        }
        contentScroll = scroll
        // The page runs on behind the bar, which fades what scrolls under it.
        setContentScrollView(scroll, for: .top)
        yieldToBackSwipe()
        updateBarButtons()
        view.setNeedsLayout()
    }

    private weak var contentScroll: UIScrollView?
    /// The swipe back from the edge comes before the page's own pan: a PDF zoomed in scrolls sideways too, and took
    /// the edge swipe for itself. The edge recognizer gives up at
    /// once for a touch that does not start at the edge, so the page's scroll waits for nothing.
    private func yieldToBackSwipe() {
        guard let pop = navigationController?.interactivePopGestureRecognizer, let contentScroll else { return }
        contentScroll.panGestureRecognizer.require(toFail: pop)
    }

    fileprivate static func scrollView(in view: UIView) -> UIScrollView? {
        for child in view.subviews {
            if let scroll = child as? UIScrollView { return scroll }
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }

    /// The system could not lay the document out: its preview takes it, or the card.
    private func fallBack() {
        guard case .web(_, text: false) = content else { return }
        install(Self.previewable(name) ? .preview(previewController()) : .card)
    }

    /// The file under the message's name: the web view and the share sheet tell what a file is by it.
    private var namedFile: URL {
        let wanted = AttachmentFiles.safeName(name)
        if file.lastPathComponent == wanted { return file }
        if let namedCopy { return namedCopy }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-reader-\(UUID().uuidString)", isDirectory: true)
        let copy = folder.appendingPathComponent(wanted)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: copy)
            namedCopy = copy
            return copy
        } catch { return file }
    }

    private static func css(_ color: UIColor) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02x%02x%02x", Int(round(red * 255)), Int(round(green * 255)), Int(round(blue * 255)))
    }

    // MARK: Bar

    private func setUpBar() {
        // The name is given no colour at all, only its type. The glass darkens or lightens with what scrolls under it
        // and gives what is on it the ink that reads; a colour set here — even through `baseForegroundColor` — is kept
        // as it is, and was lost: dark on a dark slide, white on a white page.
        var capsule = PairxGlass.button()
        // A Word file with «Редактировать в Zeyt» says «Word · только просмотр» whole, without its size.
        let sizeText = size > 0 && actions.editInZeyt == nil ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : ""
        let details = [sizeText, author].filter { !$0.isEmpty }.joined(separator: " · ")
        capsule.title = name; capsule.subtitle = details
        capsule.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var out = $0; out.font = .systemFont(ofSize: 15, weight: .semibold); return out }
        capsule.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var out = $0; out.font = .systemFont(ofSize: 12); return out }
        if !PairxGlass.available { capsule.baseForegroundColor = palette.text }
        capsule.titleAlignment = .center; capsule.titleLineBreakMode = .byTruncatingMiddle; capsule.subtitleLineBreakMode = .byTruncatingTail
        capsule.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)
        titleButton.configuration = capsule
        // A name plate, not a control.
        titleButton.isUserInteractionEnabled = false
        titleButton.accessibilityTraits = .header
        // With the Word line the name may leave the middle a little rather than cut «Word · только просмотр».
        titleButton.setContentCompressionResistancePriority(actions.editInZeyt != nil ? .defaultHigh + 1 : .defaultLow, for: .horizontal)

        titleButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        navigationItem.title = name
        navigationItem.titleView = titleButton
        if closes {
            let close = UIBarButtonItem(image: UIImage(systemName: "xmark"), primaryAction: UIAction { [weak self] _ in self?.leave() })
            close.accessibilityLabel = Strings.Common.close
            navigationItem.leftBarButtonItem = close
        }
        setUpWordLine()
        updateBarButtons()
    }

    /// The search stands in the bar only over what can be searched; the name takes its room otherwise.
    private func updateBarButtons() {
        switch content {
        case .pdf, .web: navigationItem.rightBarButtonItems = [more, search]
        case .preview, .card: navigationItem.rightBarButtonItems = [more]
        }
    }

    private func moreItems() -> [UIMenuElement] {
        var items: [UIMenuElement] = []

        if case .web(_, text: true) = content {
            let sizes = Self.textSizes, current = textSize
            let smaller = UIAction(title: Strings.Document.textSmaller, image: UIImage(systemName: "textformat.size.smaller"),
                                   attributes: current == sizes.first ? [.keepsMenuPresented, .disabled] : .keepsMenuPresented) { [weak self] _ in self?.stepText(-1) }
            let larger = UIAction(title: Strings.Document.textLarger, image: UIImage(systemName: "textformat.size.larger"),
                                  attributes: current == sizes.last ? [.keepsMenuPresented, .disabled] : .keepsMenuPresented) { [weak self] _ in self?.stepText(1) }
            let row = UIMenu(options: .displayInline, children: [smaller, larger])
            row.preferredElementSize = .medium
            items.append(row)
        }
        var message: [UIMenuElement] = []
        if actions.showInChat != nil {
            message.append(UIAction(title: Strings.Profile.showInChat, image: UIImage(systemName: "bubble.left.and.text.bubble.right")) { [weak self] _ in
                self?.leave(animated: false) { $0.showInChat?() }
            })
        }
        if actions.forward != nil {
            message.append(UIAction(title: Strings.Chat.forward, image: UIImage(systemName: "arrowshape.turn.up.right")) { [weak self] _ in
                self?.leave(animated: false) { $0.forward?() }
            })
        }
        if !message.isEmpty { items.append(UIMenu(options: .displayInline, children: message)) }
        items.append(UIMenu(options: .displayInline, children: [
            UIAction(title: Strings.Chat.linkShare, image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.share(from: self?.more) },
            UIAction(title: Strings.Profile.saveToFiles, image: UIImage(systemName: "folder")) { [weak self] _ in self?.save() },
        ]))
        return items
    }

    /// While the copy is made: the line says «Создаём копию…» and its action is «Отмена» (`cancel`); after,
    /// the line and «Редактировать в Zeyt» as they were.
    func setMakingCopy(_ busy: Bool, cancel: (() -> Void)? = nil) {
        cancelMaking = busy ? cancel : nil
        edit.configuration?.title = busy && cancel != nil ? Strings.Common.cancel : Strings.DocsWord.editInZeyt
        edit.isEnabled = !busy || cancel != nil
        setWordWords(busy ? Strings.DocsWord.makingCopy : Strings.DocsWord.line)
        UIAccessibility.post(notification: .layoutChanged, argument: busy ? wordWords : nil)
    }

    /// The line's words, whole (UILabel hyphenates Russian on iOS 26 whatever the paragraph says: a word joiner between
    /// the letters keeps each word whole); VoiceOver reads the plain words.
    private func setWordWords(_ text: String) {
        let style = UITraitCollection(userInterfaceStyle: traitCollection.userInterfaceStyle)
        let paragraph = NSMutableParagraphStyle()
        paragraph.hyphenationFactor = 0
        let whole = text.split(separator: " ", omittingEmptySubsequences: false)
            .map { $0.map(String.init).joined(separator: "\u{2060}") }.joined(separator: " ")
        wordWords.accessibilityLabel = text
        wordWords.attributedText = NSAttributedString(string: whole, attributes: [
            .paragraphStyle: paragraph, .font: UIFont.preferredFont(forTextStyle: .footnote),
            .foregroundColor: UIColor.pairxText.resolvedColor(with: style),
        ])
    }

    /// The quiet line of §12 under the bar, in the app's theme: what the file is and the one action; on the largest text
    /// the action goes under the words.
    private func setUpWordLine() {
        guard actions.editInZeyt != nil else { return }
        let style = UITraitCollection(userInterfaceStyle: traitCollection.userInterfaceStyle)
        wordLine.backgroundColor = UIColor.pairxSurface.resolvedColor(with: style)
        wordLine.layer.cornerRadius = 14
        wordLine.layer.cornerCurve = .continuous
        let label = wordWords
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        setWordWords(Strings.DocsWord.line)
        var button = UIButton.Configuration.plain()
        button.title = Strings.DocsWord.editInZeyt
        button.baseForegroundColor = UIColor.pairxText.resolvedColor(with: style)
        button.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var out = $0; let f = UIFont.preferredFont(forTextStyle: .footnote); out.font = UIFont(descriptor: f.fontDescriptor.withSymbolicTraits(.traitBold) ?? f.fontDescriptor, size: 0); return out }
        button.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 4)
        edit.configuration = button
        edit.setContentCompressionResistancePriority(.required, for: .horizontal)
        edit.setContentHuggingPriority(.required, for: .horizontal)
        edit.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if let cancel = self.cancelMaking { cancel() } else { self.actions.editInZeyt?(self) }
        }, for: .touchUpInside)
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let row = UIStackView(arrangedSubviews: [label, edit])
        row.axis = large ? .vertical : .horizontal
        row.alignment = large ? .leading : .center
        row.spacing = large ? 2 : 8
        row.translatesAutoresizingMaskIntoConstraints = false
        wordLine.addSubview(row)
        wordLine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(wordLine)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: wordLine.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: wordLine.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: wordLine.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: wordLine.bottomAnchor, constant: -4),
            edit.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            wordLine.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            wordLine.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            wordLine.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
        ])
    }

    /// How much lower than the bar the page begins: the Word line, when it is there.
    private var lineHeight: CGFloat {
        guard actions.editInZeyt != nil, wordLine.superview != nil else { return 0 }
        return wordLine.bounds.height + 12
    }

    private func stepText(_ step: Int) {
        guard case .web(let web, text: true) = content, let index = Self.textSizes.firstIndex(of: textSize),
              Self.textSizes.indices.contains(index + step) else { return }
        textSize = Self.textSizes[index + step]
        // The app's own script; the page's scripts stay off.
        web.evaluateJavaScript("document.documentElement.style.fontSize='\(textSize)%'")
    }

    private func find() {
        let interaction: UIFindInteraction?
        switch content {
        case .pdf(let pdf): interaction = pdf.findInteraction
        case .web(let web, _): interaction = web.findInteraction
        case .preview, .card: interaction = nil
        }
        interaction?.presentFindNavigator(showingReplace: false)
    }

    private func leave(animated: Bool = true, then: ((Actions) -> Void)? = nil) {
        let actions = actions
        if let navigation = navigationController, navigation.viewControllers.count > 1, navigation.topViewController === self {
            navigation.popViewController(animated: animated)
            then?(actions)
        } else if presentingViewController != nil {
            dismiss(animated: true) { then?(actions) }
        }
    }

    private func share(from anchor: (any UIPopoverPresentationControllerSourceItem)?) {
        let sheet = UIActivityViewController(activityItems: [namedFile], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceItem = anchor ?? more
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func save() {
        whenFree { [weak self] in
            guard let self else { return }
            self.present(UIDocumentPickerViewController(forExporting: [self.namedFile], asCopy: true), animated: true)
        }
    }

    // MARK: Scrolling

    private func scrolled(_ scroll: UIScrollView, from old: CGFloat, to new: CGFloat) {
        let top = -scroll.adjustedContentInset.top
        // Above the first page there is only the frame around the pages, in the look chosen on opening.
        if new <= top + Self.startReach { pageUnderClock = nil; clockOverDark = nil } else { followClock() }
        guard scroll.isTracking || scroll.isDecelerating, !scroll.isZooming, !scroll.isZoomBouncing else { return }
        if new <= top + 8 { travel = 0; setLineHidden(false); return }
        // The rubber band at the end is not a scroll back.
        guard new < scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom else { return }
        let step = new - old
        if (step > 0) != (travel > 0) { travel = 0 }
        travel += step
        if travel > 32 { setLineHidden(true) } else if travel < -32 { setLineHidden(false) }
    }

    private func setLineHidden(_ hidden: Bool) {
        guard hidden != lineHidden, wordLine.superview != nil else { return }
        lineHidden = hidden
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.wordLine.alpha = hidden ? 0 : 1
            self.wordLine.transform = hidden ? CGAffineTransform(translationX: 0, y: -16) : .identity
        }
    }

    /// The page on screen in the badge for a moment, at the start and each time it changes.
    private func showPage() {
        guard case .pdf(let pdf) = content, let document = pdf.document, document.pageCount > 1, let page = pdf.currentPage else { return }
        badge.text = Strings.Document.pageOf(document.index(for: page) + 1, document.pageCount)
        view.setNeedsLayout()
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hideBadge), object: nil)
        UIView.animate(withDuration: 0.15, delay: 0, options: .beginFromCurrentState) { self.badge.alpha = 1 }
        perform(#selector(hideBadge), with: nil, afterDelay: 2)
    }
    @objc private func hideBadge() {
        UIView.animate(withDuration: 0.3, delay: 0, options: .beginFromCurrentState) { self.badge.alpha = 0 }
    }

    // MARK: Card

    private func cardView() -> UIView {
        let holder = UIView()
        holder.backgroundColor = palette.background
        let archive = UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .archive) == true
        let icon = UIImageView(image: UIImage(systemName: archive ? "doc.zipper" : "doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)))
        icon.tintColor = palette.accent; icon.contentMode = .center
        icon.backgroundColor = palette.accentSoft
        icon.layer.cornerRadius = 22; icon.layer.cornerCurve = .continuous
        let title = UILabel()
        title.text = name; title.font = .systemFont(ofSize: 17, weight: .semibold); title.textColor = palette.text
        title.numberOfLines = 2; title.lineBreakMode = .byTruncatingMiddle; title.textAlignment = .center
        let detail = UILabel()
        detail.text = size > 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : nil
        detail.font = .systemFont(ofSize: 14); detail.textColor = palette.muted; detail.textAlignment = .center
        let note = UILabel()
        note.text = Strings.Document.noPreview + "\n" + Strings.Document.noPreviewNote
        note.font = .systemFont(ofSize: 15); note.textColor = palette.muted; note.numberOfLines = 0; note.textAlignment = .center

        var primary = UIButton.Configuration.filled()
        primary.title = Strings.Document.openIn; primary.cornerStyle = .capsule
        primary.baseBackgroundColor = .pairxAccentFill; primary.baseForegroundColor = .pairxOnAccentFill
        primary.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var out = $0; out.font = .systemFont(ofSize: 17, weight: .semibold); return out }
        let open = UIButton(configuration: primary)
        open.addAction(UIAction { [weak self, weak open] _ in self?.share(from: open) }, for: .touchUpInside)
        var secondary = UIButton.Configuration.plain()
        secondary.title = Strings.Profile.saveToFiles; secondary.baseForegroundColor = palette.accent
        let keep = UIButton(configuration: secondary)
        keep.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [icon, title, detail, note, open, keep])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 8
        stack.setCustomSpacing(18, after: icon); stack.setCustomSpacing(4, after: title)
        stack.setCustomSpacing(14, after: detail); stack.setCustomSpacing(28, after: note); stack.setCustomSpacing(6, after: open)
        stack.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 84), icon.heightAnchor.constraint(equalToConstant: 84),
            open.heightAnchor.constraint(equalToConstant: 50), open.widthAnchor.constraint(equalTo: stack.widthAnchor),
            keep.heightAnchor.constraint(greaterThanOrEqualToConstant: 44), keep.widthAnchor.constraint(equalTo: stack.widthAnchor),
            // The texts take the card's width; centred alone they would be no wider than the icon.
            title.widthAnchor.constraint(equalTo: stack.widthAnchor), detail.widthAnchor.constraint(equalTo: stack.widthAnchor),
            note.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -32),
        ])
        icon.clipsToBounds = true
        return holder
    }

    // MARK: Web view

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        if action.navigationType == .linkActivated {
            // A link in the document opens outside the reader, and only a web one.
            if let url = action.request.url, scheme == "https" || scheme == "http" { UIApplication.shared.open(url) }
            decisionHandler(.cancel)
            return
        }
        // The document itself and what the system makes of it; the reader goes nowhere else.
        decisionHandler(scheme == "file" || scheme == "about" || scheme == "data" || scheme == "blob" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fallBack() }
    /// Too heavy for the web view: its process went and left a blank page.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fallBack() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fallBack() }

    // MARK: Preview

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { namedFile as NSURL }
}

extension PhotoViewerController {
    /// A picture sent as a file and downloaded: the photo viewer over it alone, with a zoom and «Сохранить в Фото»,
    /// as a photo of the chat has. Nil for any other file, and for a picture too large to decode whole.
    static func imageFile(_ file: URL, message: PairxMessage, author: String, mine: Bool) -> PhotoViewerController? {
        guard let media = message.media, message.photo_id == nil, DocumentKind.of(name: media.name, size: media.size) == .image else { return nil }
        let item = PhotoViewerItem(imageFile: file, id: message.id, author: author, date: Date(timeIntervalSince1970: message.created_at),
                                   caption: message.text, mine: mine)
        return PhotoViewerController(items: [item], current: item.id)
    }
}

/// The search takes a found word to the very top of the view, which is behind the bar: here it comes to rest under it.
private final class ReaderPDFView: PDFView {
    override func go(to rect: CGRect, on page: PDFPage) {
        super.go(to: rect, on: page)
        guard let scroll = DocumentReaderController.scrollView(in: self) else { return }
        let hidden = scroll.adjustedContentInset.top + 24 - convert(rect, from: page).minY
        if hidden > 0 { scroll.contentOffset.y = max(-scroll.adjustedContentInset.top, scroll.contentOffset.y - hidden) }
    }
}

/// «3 из 12» over the foot of a PDF: white on a dark plate in both themes, since the pages under it are paper.
private final class ReaderBadge: UIView {
    private let label = UILabel()
    var text: String? { get { label.text } set { label.text = newValue } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 0.1, alpha: 0.78)
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold); label.textAlignment = .center
        label.textColor = .white
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = label.sizeThatFits(size)
        return CGSize(width: ceil(text.width) + 28, height: 30)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        label.frame = bounds
    }
}
