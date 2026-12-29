import PairxApps
import SwiftUI
import SafariServices
import UIKit
import WebKit

/// An opened app: full screen, Pairx's glass header that the app cannot
/// cover (close or back, the name and who made it, the menu), the app's native buttons at the bottom, a splash in the
/// app's colour until it is ready. Before the app runs: the person's consent.
/// The app talks to Pairx only through the bridge, served here (`AppBridgeHandler`).
@MainActor final class AppContainerController: UIViewController {
    /// Sets the live card of a chat instance's message (card.set): the
    /// line, people by their IDs in the app, and whether it is everyone else's turn.
    typealias CardSetter = @MainActor (String?, [String], Bool) async throws -> Void
    private let backend: any AppsBackend
    private let cache: AppFileCache
    private let previewing: Bool
    /// The conversation of a chat instance: its members for chat.members.
    private let chat: String?
    private let opener: () async throws -> (AppOpened, AppChatTokens?, String?)
    /// What is known of the app before the service answers.
    private let face: AppFace?
    /// Sets the card of the chat instance's message; nil outside a chat.
    private let card: CardSetter?

    private var opened: AppOpened?
    private var opening: AppOpening?
    private var sandbox: AppSandbox?
    private var chatTokens: AppChatTokens?
    private var filesAhead: AppFilesAhead?
    private var author: String?
    /// A strip under the header that follows something outside the app: a video chat's, for its app (CallApps.swift).
    var strip: UIViewController?
    /// The chat message whose instance this is, when opened from one: the same instance is not opened over itself.
    var messageID: String?
    /// Set only when opened from a bot's `KeyboardButton.web_app` (`bot.sendData`).
    var onBotSendData: (@MainActor (String) async throws -> Void)?
    private var showsBack = false
    /// Counts the openings: an answer to one before a restart, or come after the closing, changes nothing (`gone`).
    private var run = 0
    private var closed = false
    /// A `qr.scan` camera is open: a second call waits for nothing and is refused.
    private var scanningQR = false
    private var loading: NSKeyValueObservation?

    // As the chat's header: glass over the app's background, no bar of its own (a filled surface before iOS 26).
    private let header = UIView()
    private let titleGlass = PairxGlass.view(interactive: false)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let closeButton = AppContainerController.glassButton("xmark", label: Strings.Common.close)
    private let menuButton = AppContainerController.glassButton("ellipsis", label: Strings.Chat.more)
    private let footer = UIView()
    private let mainButton = UIButton(type: .system)
    /// ui.secondaryButton (bridge 1.1): left of the main one, or the whole width alone.
    private let secondaryButton = UIButton(type: .system)
    /// chat.members of this opening: the members' IDs in the app by account, and every name read so far by ID.
    private var memberIDs: [String: String] = [:]
    private var memberNames: [String: String] = [:]
    private var memberScan: (cursor: String?, done: Bool) = (nil, false)
    private var profilePhoto: String??
    /// share.toChat's picker while it is open: answers once, with nil when it is closed without a chat.
    private var picking: ((Conversation??) -> Void)?
    private let splash = UIView()
    private let splashIcon = UIImageView(image: PairxGlyph.apps.image(side: 56))
    /// The icon the splash shows or waits for, by its hash; the grid stays for an app without one.
    private var splashHash: String?
    /// A game of the catalog loads under the games screen's joystick, the other apps under the grid.
    private let splashGame = PairxAnimationView()
    private let splashName = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let problem = UILabel()
    /// Pairx's own games draw edge to edge, under the header and the footer, which float over the page with no bar of their
    /// own: the page's backdrop is a gradient no bar's colour could match. `ui.safeArea` tells such a page
    /// what the header and the footer cover. Other apps keep the bars: a page that ignores the safe area must not go under them.
    /// A call's strip floats with the header.
    private var edgeToEdge: Bool {
        guard let app = opened?.app else { return false }
        return app.isOfficial && app.catalog?.category == "games"
    }
    private var webBottom: NSLayoutConstraint?
    private var webAboveFooter: NSLayoutConstraint?
    /// A card.set waiting for its turn to go, and the calls it replaced: they answer with it.
    private struct CardCall { let text: String?; let turn: [String]; let others: Bool; let replies: [CheckedContinuation<Any, Error>] }
    private var cardNext: CardCall?
    private var cardTask: Task<Void, Never>?
    private var cardSentAt: TimeInterval = 0

    init(backend: any AppsBackend, cache: AppFileCache, previewing: Bool, chat: String? = nil, card: CardSetter? = nil, face: AppFace? = nil,
         open: @escaping () async throws -> (AppOpened, AppChatTokens?, String?)) {
        self.backend = backend; self.cache = cache; self.previewing = previewing; self.chat = chat; self.card = card; self.face = face; self.opener = open
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .appBackground
        buildHeader()
        buildStrip()
        buildFooter()
        buildSplash()
        if let face { draw(face) }
        Task { await start() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { await AppSandbox.warm() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        closed = true
        teardown()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard previous?.userInterfaceStyle != traitCollection.userInterfaceStyle, let sandbox else { return }
        let theme = theme()
        Task {
            await sandbox.emit("theme.changed", data: theme)
            // The page repaints for the new theme; the bar follows once it has.
            try? await Task.sleep(nanoseconds: 300_000_000)
            matchPage()
        }
    }

    /// The sandbox holds its handler (this controller): closing breaks the cycle and stops the live updates.
    private func teardown() {
        // «В приложении «…»» goes with the app; a preview was never told.
        if !previewing, opened != nil { AppsRuntime.shared.appOpened(nil) }
        cardTask?.cancel(); cardTask = nil
        for reply in cardNext?.replies ?? [] { reply.resume(throwing: AppBridgeError("internal")) }
        cardNext = nil
        picking?(nil)
        loading = nil
        opening?.stop()
        opening = nil
        filesAhead?.cancel()
        filesAhead = nil
        sandbox?.close()
        sandbox?.webView.removeFromSuperview()
        sandbox = nil
    }

    // MARK: - Opening

    private func gone(_ run: Int) -> Bool { closed || isBeingDismissed || self.run != run }

    private func start() async {
        guard !closed, !isBeingDismissed else { return }
        run += 1
        let run = run
        do {
            let opened = try await openWithConsent(run)
            guard !gone(run) else { return }
            // An app made for a newer bridge than this Pairx speaks would find what it needs missing (min_bridge).
            guard opened.app.version.manifest.bridgeSupported else { fail(Strings.Apps.updateToOpen); return }
            show(opened)
            if !previewing { AppsRuntime.shared.remember(opened.app, for: cache) }
            let opening = AppOpening(backend: backend, opened: opened, chatTokens: chatTokens)
            opening.onChanges = { [weak self] changes in
                guard let sandbox = self?.sandbox else { return }
                Task { await sandbox.emit("storage.changed", data: ["changes": changes.map(\.any)]) }
            }
            opening.onReset = { [weak self] in
                guard let sandbox = self?.sandbox else { return }
                Task { await sandbox.emit("storage.reset") }
            }
            opening.onGone = { [weak self] in self?.fail(Strings.Apps.gone) }
            opening.onPresent = { [weak self] ids in
                guard let self, let sandbox = self.sandbox else { return }
                let here = self.here(ids)
                Task { await sandbox.emit("context.presence", data: ["ids": here]) }
            }
            opening.onMatch = { [weak self] match in
                guard let sandbox = self?.sandbox else { return }
                Task { await sandbox.emit("match.changed", data: ["match": match.any]) }
            }
            // «В приложении «…»» where my «в сети» is shown; a preview is nobody's business.
            if !previewing { AppsRuntime.shared.appOpened(opened.app.id) }
            self.opening = opening
            let files: [String: Data]
            if let filesAhead, filesAhead.isOf(opened.app.version), let ready = await filesAhead.files() { files = ready }
            else { files = try await cache.files(for: opened.app.version) { [backend] hash in try await backend.file(hash) } }
            guard !gone(run) else { return }
            let bundle = AppBundle(files: files, entry: opened.app.version.manifest.entry)
            let sandbox = try await AppSandbox.make(bundle: bundle, contextID: Self.contextHost(opened.contextID), seed: seed(opened), handler: self)
            // Closed or restarted while the files were coming.
            guard !gone(run), self.opening === opening else { sandbox.close(); return }
            sandbox.dialogs = self
            sandbox.onTerminate = { [weak self] in self?.fail(Strings.Apps.crashed) }
            self.sandbox = sandbox
            install(sandbox.webView)
            sandbox.load()
            opening.start()
        } catch {
            guard !gone(run) else { return }
            let known = error as? AppsError
            if known?.code == "cancelled" { dismiss(animated: true) } else { fail(known?.message ?? Strings.Apps.openFailed) }
        }
    }

    /// Opens; asks for the person's consent when the service wants it, then opens again. Nobody is asked their age: every
    /// app is for everyone.
    private func openWithConsent(_ run: Int) async throws -> AppOpened {
        while true {
            let (opened, token, author) = try await opener()
            // Nobody is asked, and nothing allowed, for a screen that has been closed.
            guard !gone(run) else { throw CancellationError() }
            chatTokens = token
            // Opened from the catalog, a partner's app is signed by its publisher.
            self.author = author ?? (opened.app.isOfficial ? nil : opened.app.catalog?.publisher)
            if opened.needsConsent.isEmpty { return opened }
            let version = opened.app.version
            if version.manifest.bridgeSupported, filesAhead?.isOf(version) != true {
                filesAhead?.cancel()
                filesAhead = AppFilesAhead(version, cache: cache) { [backend] hash in try await backend.file(hash) }
            }
            // No first-opening screen: the app's own storage is given at once; only what is
            // the person's — their name and photo, the chat's members — is asked, in a short alert.
            let personal = opened.needsConsent.filter { $0 != "storage" }
            if !personal.isEmpty {
                show(opened)
                guard await ask(personal, of: opened) else { throw AppsError(code: "cancelled", message: "", status: 0) }
            }
            do { _ = try await backend.grant(app: opened.app.id, permissions: opened.needsConsent, version: opened.app.version.number) }
            // Another version came out meanwhile, with other servers or another policy: opened again, the person sees those.
            catch let error as AppsError where error.code == "conflict" {}
            guard !gone(run) else { throw CancellationError() }
        }
    }

    private func ask(_ permissions: [String], of opened: AppOpened) async -> Bool {
        await withCheckedContinuation { continuation in
            let network = opened.app.network(askedWith: permissions)
            // The person sees which servers get the data, not only that some do, and that their name goes there too.
            var lines = permissions.filter { $0 != "network" || network == nil }.map(AppPermissionText.describe)
            if let network {
                let hosts = network.hosts.joined(separator: ", ")
                lines.append(opened.app.sharesName ? Strings.Apps.serversConsentName(hosts) : Strings.Apps.serversConsent(hosts))
            }
            let text = lines.count == 1 ? lines[0] : lines.map { "• " + $0 }.joined(separator: "\n")
            let alert = UIAlertController(title: Strings.Apps.asksAccess(opened.app.version.manifest.name), message: text, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Apps.denyAccess, style: .cancel) { _ in continuation.resume(returning: false) })
            let allow = UIAlertAction(title: Strings.Apps.allowAccess, style: .default) { _ in continuation.resume(returning: true) }
            alert.addAction(allow)
            alert.preferredAction = allow
            if let policy = network?.policyURL {
                // The policy opens over the app, and the question comes back once it is closed.
                alert.addAction(UIAlertAction(title: Strings.Apps.serversPolicy, style: .default) { [weak self] _ in
                    guard let self else { continuation.resume(returning: false); return }
                    self.read(policy) { Task { continuation.resume(returning: await self.ask(permissions, of: opened)) } }
                })
            }
            present(alert, animated: true)
        }
    }

    private func read(_ page: URL, then: @escaping () -> Void) {
        let reader = PolicyReader(url: page)
        reader.closed = then
        present(reader, animated: true)
    }

    private func seed(_ opened: AppOpened) -> [String: Any] {
        var launch: [String: Any] = ["app": opened.app.id, "context": opened.contextKind, "version": opened.app.version.number]
        if let token = opened.launchToken { launch["token"] = token }
        if let user = opened.appUser { launch["user"] = user }
        if let start = opened.start { launch["start_param"] = start }
        // The language Pairx is shown in.
        launch["lang"] = AppLanguage.code
        let privateItems = opened.snapshot?["private"]?.any ?? [String: Any]()
        return ["launch": launch, "private": privateItems]
    }

    /// The sandbox's origin host: lowercase letters and digits, one per context.
    static func contextHost(_ id: String) -> String {
        "c" + String(id.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(60))
    }

    // MARK: - Chrome

    private func show(_ opened: AppOpened) {
        self.opened = opened
        draw(AppFace(opened.app))
        if previewing { subtitleLabel.text = Strings.Apps.previewNote }
        else if !opened.app.isOfficial { subtitleLabel.text = author.map { Strings.Apps.userCodeNamed($0) } ?? Strings.AppCard.userCode }
        menuButton.menu = menu()
    }

    /// The name and the splash. Who made an app that is not Zeyt's is said once the service has.
    private func draw(_ face: AppFace) {
        // Before the view is in a window its traits do not know the style it was given.
        let dark = (overrideUserInterfaceStyle == .unspecified ? traitCollection.userInterfaceStyle : overrideUserInterfaceStyle) == .dark
        titleLabel.text = face.name
        if face.official { subtitleLabel.attributedText = Self.officialMark() } else { subtitleLabel.text = nil }
        splashName.text = face.name
        splashIcon.isHidden = face.game
        if face.game { splashGame.show(.gamesJoystick, dark: dark) }
        splashGame.isHidden = !face.game
        splash.backgroundColor = face.colors.flatMap { UIColor(appHex: dark ? $0.dark : $0.light) } ?? .appBackground
        guard let hash = face.icon, !face.game, hash != splashHash else { return }
        splashHash = hash
        Task { [weak self] in
            guard let image = await AppsRuntime.shared.icon(hash), let self, self.splashHash == hash else { return }
            self.splashIcon.contentMode = .scaleAspectFill
            self.splashIcon.layer.cornerRadius = 56 * 0.24
            self.splashIcon.layer.cornerCurve = .continuous
            self.splashIcon.clipsToBounds = true
            UIView.transition(with: self.splashIcon, duration: 0.15, options: .transitionCrossDissolve) { self.splashIcon.image = image }
        }
    }

    private static func glassButton(_ symbol: String, label: String) -> UIButton {
        var config = PairxGlass.button()
        config.image = PairxGlass.symbol(symbol)
        config.baseForegroundColor = .pairxText
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        return button
    }

    private func setCloseSymbol(_ symbol: String) {
        closeButton.configuration?.image = PairxGlass.symbol(symbol)
    }

    private func buildHeader() {
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold); titleLabel.textAlignment = .center; titleLabel.textColor = .pairxText
        subtitleLabel.font = .systemFont(ofSize: 12); subtitleLabel.textColor = .pairxMuted; subtitleLabel.textAlignment = .center
        closeButton.addAction(UIAction { [weak self] _ in self?.closeOrBack() }, for: .touchUpInside)
        menuButton.showsMenuAsPrimaryAction = true
        titleGlass.clipsToBounds = true
        titleGlass.layer.cornerRadius = 22
        titleGlass.layer.cornerCurve = .continuous
        if !PairxGlass.available { titleGlass.backgroundColor = .pairxSurface }
        let titles = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel]); titles.axis = .vertical; titles.spacing = 1
        for item in [closeButton, menuButton, titleGlass] as [UIView] { item.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(item) }
        titles.translatesAutoresizingMaskIntoConstraints = false
        titleGlass.contentView.addSubview(titles)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor), header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor), header.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
            closeButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16), closeButton.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -6),
            closeButton.widthAnchor.constraint(equalToConstant: 44), closeButton.heightAnchor.constraint(equalToConstant: 44),
            menuButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16), menuButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            menuButton.widthAnchor.constraint(equalToConstant: 44), menuButton.heightAnchor.constraint(equalToConstant: 44),
            titleGlass.centerXAnchor.constraint(equalTo: header.centerXAnchor), titleGlass.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            titleGlass.heightAnchor.constraint(equalToConstant: 44),
            titleGlass.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 10),
            titles.leadingAnchor.constraint(equalTo: titleGlass.contentView.leadingAnchor, constant: 18),
            titles.trailingAnchor.constraint(equalTo: titleGlass.contentView.trailingAnchor, constant: -18),
            titles.centerYAnchor.constraint(equalTo: titleGlass.contentView.centerYAnchor),
        ])
    }

    private func buildFooter() {
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.isHidden = true
        view.addSubview(footer)
        var config = PairxGlass.prominent(tint: .pairxAccentFill, foreground: .pairxOnAccentFill)
        config.buttonSize = .large
        mainButton.configuration = config
        mainButton.addAction(UIAction { [weak self] _ in
            guard let sandbox = self?.sandbox else { return }
            Task { await sandbox.emit("ui.mainButton.clicked") }
        }, for: .touchUpInside)
        // The second button is plain glass beside the main one's prominent glass, in the accent.
        var second = PairxGlass.button()
        second.baseForegroundColor = .pairxAccent
        second.buttonSize = .large
        secondaryButton.configuration = second
        secondaryButton.addAction(UIAction { [weak self] _ in
            guard let sandbox = self?.sandbox else { return }
            Task { await sandbox.emit("ui.secondaryButton.clicked") }
        }, for: .touchUpInside)
        mainButton.isHidden = true
        secondaryButton.isHidden = true
        // The second one left of the main one, equal widths; one alone takes the row.
        let buttons = UIStackView(arrangedSubviews: [secondaryButton, mainButton])
        buttons.axis = .horizontal; buttons.distribution = .fillEqually; buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(buttons)
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor), footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            buttons.topAnchor.constraint(equalTo: footer.topAnchor, constant: 10), buttons.heightAnchor.constraint(equalToConstant: 50),
            buttons.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16), buttons.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    /// Under the header, above the app: the web view starts below it.
    private func buildStrip() {
        guard let strip else { return }
        addChild(strip)
        strip.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(strip.view)
        NSLayoutConstraint.activate([
            strip.view.topAnchor.constraint(equalTo: header.bottomAnchor), strip.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            strip.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        strip.didMove(toParent: self)
    }

    private func buildSplash() {
        splash.backgroundColor = .appBackground
        splash.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(splash, belowSubview: header)
        splashIcon.tintColor = .pairxAccent; splashIcon.contentMode = .scaleAspectFit
        splashName.font = .systemFont(ofSize: 20, weight: .semibold); splashName.textColor = .pairxText
        problem.font = .systemFont(ofSize: 15); problem.textColor = .pairxMuted; problem.numberOfLines = 0; problem.textAlignment = .center; problem.isHidden = true
        spinner.startAnimating()
        splashGame.isHidden = true
        let stack = UIStackView(arrangedSubviews: [splashIcon, splashGame, splashName, spinner, problem]); stack.axis = .vertical; stack.alignment = .center; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        splash.addSubview(stack)
        NSLayoutConstraint.activate([
            splash.topAnchor.constraint(equalTo: view.topAnchor), splash.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            splash.leadingAnchor.constraint(equalTo: view.leadingAnchor), splash.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splashIcon.widthAnchor.constraint(equalToConstant: 56), splashIcon.heightAnchor.constraint(equalToConstant: 56),
            splashGame.widthAnchor.constraint(equalToConstant: 112), splashGame.heightAnchor.constraint(equalToConstant: 112),
            stack.centerXAnchor.constraint(equalTo: splash.centerXAnchor), stack.centerYAnchor.constraint(equalTo: splash.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: splash.leadingAnchor, constant: 32),
        ])
    }

    private func install(_ webView: WKWebView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.isOpaque = false
        webView.backgroundColor = .appBackground
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        view.insertSubview(webView, belowSubview: splash)
        let edge = edgeToEdge
        webBottom = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        webAboveFooter = webView.bottomAnchor.constraint(equalTo: edge ? view.bottomAnchor : footer.topAnchor)
        if edge { footer.backgroundColor = .clear }
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: edge ? view.topAnchor : strip?.view.bottomAnchor ?? header.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        layoutFooter()
        // Code written with AI rarely says it is ready: the splash also goes a moment after the page has loaded.
        loading = webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            guard !view.isLoading else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                // Restarted meanwhile: the splash is of the next page, which has not loaded yet.
                guard let self, self.sandbox?.webView === view else { return }
                self.matchPage()
                self.hideSplash()
            }
        }
    }

    /// The bar takes the page's own background: no seam between our glass and the app.
    /// WebKit's `underPageBackgroundColor` gives back the view's own colour for a page that is not opaque, so the bar
    /// stayed grey above a white app: the page's computed background is read instead, in our own script world, where
    /// the page's code cannot answer for it; `theme-color` and the old way remain behind it.
    private func matchPage() {
        guard let webView = sandbox?.webView else { return }
        let script = """
        (() => { for (const e of [document.body, document.documentElement]) { if (!e) continue;
          const c = getComputedStyle(e).backgroundColor; if (c && c !== 'transparent' && !/rgba\\(.*,\\s*0\\)$/.test(c)) return c } return '' })()
        """
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self, weak webView] result in
            guard let self, let webView else { return }
            let page = (try? result.get() as? String).flatMap(Self.cssColor)
            guard let color = page ?? webView.themeColor ?? webView.underPageBackgroundColor else { return }
            self.view.backgroundColor = color
            if !self.edgeToEdge { self.footer.backgroundColor = color }
        }
    }

    /// «rgb(255, 255, 255)» or an opaque «rgba(…, 1)», as getComputedStyle writes colours.
    static func cssColor(_ value: String) -> UIColor? {
        let parts = value.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3 || (parts.count == 4 && parts[3] >= 1) else { return nil }
        return UIColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    private func layoutFooter() {
        webBottom?.isActive = footer.isHidden
        webAboveFooter?.isActive = !footer.isHidden
    }

    /// ui.mainButton and ui.secondaryButton: what is not passed keeps its text and takes its default otherwise.
    private func configure(_ button: UIButton, _ params: [String: Any]) {
        let text = (params["text"] as? String).map { String($0.prefix(40)) } ?? button.configuration?.title ?? ""
        button.configuration?.title = text
        button.isEnabled = params["enabled"] as? Bool ?? true
        button.configuration?.showsActivityIndicator = params["progress"] as? Bool ?? false
        button.isHidden = !(params["visible"] as? Bool ?? true) || text.isEmpty
        let hidden = mainButton.isHidden && secondaryButton.isHidden
        if footer.isHidden != hidden {
            footer.isHidden = hidden
            layoutFooter()
        }
    }

    private func hideSplash() {
        guard !splash.isHidden, problem.isHidden, sandbox != nil else { return }
        UIView.animate(withDuration: 0.2, animations: { self.splash.alpha = 0 }) { _ in
            // Shown again meanwhile, by a restart or a failure.
            guard self.splash.alpha == 0 else { return }
            self.splash.isHidden = true; self.splashGame.active = false
        }
    }

    private func fail(_ message: String) {
        splash.isHidden = false; splash.alpha = 1
        spinner.stopAnimating(); spinner.isHidden = true
        problem.text = message; problem.isHidden = false
        opening?.stop()
    }

    private func closeOrBack() {
        if showsBack, let sandbox {
            Task { await sandbox.emit("ui.backButton.clicked") }
            return
        }
        dismiss(animated: true)
    }

    private func menu() -> UIMenu {
        guard let opened else { return UIMenu(children: []) }
        var items: [UIMenuElement] = []
        if !previewing {
            // In the chats or not, as the person's list is when the menu opens.
            let id = opened.app.id
            items.append(UIDeferredMenuElement.uncached { [weak self] done in
                let inChats = AppsRuntime.shared.isInChats(id)
                done([UIAction(title: inChats ? Strings.Apps.removeFromChats : Strings.Apps.addToChats,
                               image: UIImage(systemName: inChats ? "minus.circle" : "plus.bubble")) { _ in self?.toggleInChats(id, !inChats) }])
            })
            items.append(UIAction(title: Strings.Chat.linkShare, image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.share() })
        }
        items.append(UIAction(title: Strings.Apps.about, image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.about() })
        items.append(UIAction(title: Strings.Moderation.viewCode, image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { [weak self] _ in self?.code() })
        items.append(UIAction(title: Strings.Apps.restart, image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.restart() })
        if !previewing {
            items.append(UIMenu(title: Strings.Chat.report, image: UIImage(systemName: "exclamationmark.bubble"), children: AppReport.reasons.map { reason in
                UIAction(title: reason.title) { [weak self] _ in self?.report(reason.id) }
            }))
            items.append(UIAction(title: Strings.Apps.deleteMyData, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.eraseMine(opened) })
        }
        return UIMenu(children: items)
    }

    private func toggleInChats(_ id: String, _ on: Bool) {
        Task { @MainActor [weak self] in
            let problem = await AppsRuntime.shared.setInChats(id, on)
            self?.toast(problem ?? (on ? Strings.Apps.addedToChats : Strings.Apps.removedFromChats))
        }
    }

    private func share() {
        guard let opened, let url = URL(string: opened.app.link) else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = menuButton
        whenFree { [weak self] in self?.present(activity, animated: true) }
    }

    private func about() {
        guard let opened else { return }
        let sheet = UIHostingController(rootView: AppAboutSheet(app: opened.app, author: author, previewing: previewing) { [weak self] in
            self?.dismiss(animated: true) { self?.code() }
        })
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func code() {
        guard let opened else { return }
        let sheet = UIHostingController(rootView: AppCodeView(version: opened.app.version, cache: cache, backend: backend))
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func restart() {
        // «Удалить мои данные» may answer after the closing.
        guard !closed, !isBeingDismissed else { return }
        teardown()
        chatTokens?.forget()
        splash.isHidden = false; splash.alpha = 1; spinner.isHidden = false; spinner.startAnimating(); problem.isHidden = true; splashGame.active = true
        footer.isHidden = true
        mainButton.isHidden = true
        secondaryButton.isHidden = true
        showsBack = false
        memberIDs = [:]; memberNames = [:]; memberScan = (nil, false)
        setCloseSymbol("xmark")
        Task { await start() }
    }

    private func report(_ reason: String) {
        guard let opened else { return }
        Task {
            do {
                try await backend.report(app: opened.app.id, reason: reason, comment: nil)
                toast(Strings.Apps.reportSent)
            } catch { toast((error as? AppsError)?.message ?? Strings.Story.reportFailed) }
        }
    }

    private func eraseMine(_ opened: AppOpened) {
        let alert = UIAlertController(title: Strings.Apps.deleteDataQuestion(opened.app.version.manifest.name),
                                      message: opened.contextKind == "chat" ? Strings.Apps.deleteDataChat : Strings.Apps.deleteDataRestart,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Common.delete, style: .destructive) { [weak self] _ in
            guard let self else { return }
            let tokens = self.chatTokens
            Task {
                do {
                    if let tokens { try await tokens.use { token in try await self.backend.eraseMine(context: opened.contextID, chatToken: token) } }
                    else { try await self.backend.eraseMine(context: opened.contextID, chatToken: nil) }
                    self.restart()
                } catch { self.toast((error as? AppsError)?.message ?? Strings.Apps.deleteDataFailed) }
            }
        })
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }

    private func toast(_ text: String) {
        let label = AppToastLabel()
        label.text = text; label.font = .systemFont(ofSize: 15); label.numberOfLines = 0; label.textAlignment = .center
        label.textColor = .pairxText; label.backgroundColor = .pairxSurface; label.layer.cornerRadius = 14; label.clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: footer.isHidden ? view.safeAreaLayoutGuide.bottomAnchor : footer.topAnchor, constant: -16),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
        ])
        UIView.animate(withDuration: 0.25, delay: 2.5, options: []) { label.alpha = 0 } completion: { _ in label.removeFromSuperview() }
    }

    private func theme() -> [String: Any] {
        let traits = traitCollection
        return ["scheme": traits.userInterfaceStyle == .dark ? "dark" : "light",
                "colors": ["accent": UIColor.pairxAccent.appHex(traits), "background": UIColor.appBackground.appHex(traits),
                           "surface": UIColor.pairxSurface.appHex(traits), "text": UIColor.pairxText.appHex(traits), "muted": UIColor.pairxMuted.appHex(traits)]]
    }
}

// MARK: - The bridge

extension AppContainerController: AppBridgeHandler {
    var methods: Set<String> {
        Set<String>(["app.ready", "app.close", "ui.theme", "ui.safeArea", "ui.mainButton", "ui.secondaryButton", "ui.backButton", "ui.popup", "ui.toast",
         "user.get", "context.get", "context.present", "context.members", "context.names", "storage.snapshot", "storage.write", "storage.private.set",
         "share.toChat", "card.set", "match.get", "match.sit", "match.stand", "match.start", "match.move", "match.leave", "match.again",
         "links.openApp", "clipboard.writeText", "bot.sendData", "diagnostics.error", "net.request"])
            // Bridge 1.5: only an official app may ask Zeyt's camera to read a code (AppQRScan.swift).
            .union(opened?.app.isOfficial == true ? ["qr.scan"] : [])
    }

    func handle(method: String, params: [String: Any], sandbox: AppSandbox) async throws -> Any? {
        guard let opened else { throw AppBridgeError("internal") }
        switch method {
        case "app.ready":
            hideSplash()
            return true
        case "app.close":
            dismiss(animated: true)
            return true
        case "ui.theme":
            return theme()
        case "ui.safeArea":
            if edgeToEdge {
                // What the floating header covers, and the footer's room whether or not its buttons are up now: the page
                // asks once, and a button that comes later must not cover its content.
                // A call's strip under the header, as it is now: the page asks once, so a strip that goes with the call
                // leaves its room empty rather than the page under it.
                var top = view.safeAreaInsets.top + 56
                if let strip { view.layoutIfNeeded(); top = max(top, strip.view.frame.maxY) }
                let bottom = view.safeAreaInsets.bottom + 8 + 50 + 10
                return ["top": top, "bottom": bottom, "left": view.safeAreaInsets.left, "right": view.safeAreaInsets.right]
            }
            return ["top": 0, "bottom": footer.isHidden ? view.safeAreaInsets.bottom : 0, "left": view.safeAreaInsets.left, "right": view.safeAreaInsets.right]
        case "ui.mainButton":
            configure(mainButton, params)
            return true
        case "ui.secondaryButton":
            configure(secondaryButton, params)
            return true
        case "ui.backButton":
            showsBack = params["visible"] as? Bool ?? false
            setCloseSymbol(showsBack ? "chevron.left" : "xmark")
            closeButton.accessibilityLabel = showsBack ? Strings.Common.back : Strings.Common.close
            return true
        case "ui.popup":
            return await popup(params)
        case "ui.toast":
            toast((params["text"] as? String).map { String($0.prefix(200)) } ?? "")
            return true
        case "user.get":
            var user: [String: Any] = ["id": opened.appUser ?? "", "locale": AppLanguage.code]
            // profile.basic is in the manifest only with the person's consent: the app does not run without it.
            if opened.app.version.manifest.permissions.contains("profile.basic") {
                user["name"] = selfName(opened)
                user["photo"] = await selfPhoto().map { $0 as Any } ?? NSNull()
            }
            return user
        case "context.get":
            return ["kind": opened.contextKind, "preview": previewing]
        case "context.present":
            return ["ids": here(opening?.present ?? [])]
        case "context.members":
            let cursor = params["cursor"]
            guard cursor == nil || cursor is String else { throw AppBridgeError("unsupported", Strings.Bridge.cursor) }
            let page = try await members(opened, cursor: cursor as? String)
            return ["members": page.members, "cursor": page.cursor.map { $0 as Any } ?? NSNull()]
        case "context.names":
            guard let ids = params["ids"] as? [String], ids.count <= 100 else { throw AppBridgeError("unsupported", Strings.Bridge.ids) }
            return ["names": try await names(opened, ids)]
        case "share.toChat":
            return try await share(opened, start: try startParam(params))
        case "card.set":
            return try await setCard(opened, params)
        // Bridge 1.3: matches the service plays by the game's rules.
        case "match.get":
            return try await call { try await self.requireOpening().match().any }
        case "match.sit", "match.stand", "match.start", "match.move", "match.leave", "match.again":
            var body: [String: JSONValue] = ["op": .string(String(method.dropFirst("match.".count)))]
            if let id = params["op_id"] as? String { body["op_id"] = .string(id) }
            if let move = params["move"] { body["move"] = JSONValue(any: move) }
            if let options = params["options"] { body["options"] = JSONValue(any: options) }
            let sent = body
            return try await call { try await self.requireOpening().matchAct(sent).any }
        case "links.openApp":
            guard let app = params["app"] as? String, AppRef.isID(app) else { throw AppBridgeError("unsupported", Strings.Bridge.appId) }
            return try await openApp(app, start: try startParam(params))
        case "storage.snapshot":
            return try await call { try await self.requireOpening().takeSnapshot().any }
        case "storage.write":
            let body = params.mapValues { JSONValue(any: $0) }
            return try await call { try await self.requireOpening().write(body).any }
        case "storage.private.set":
            let items = JSONValue(any: params["items"] ?? [String: Any]())
            return try await call { try await self.requireOpening().write(["op": .string("private.set"), "items": items]).any }
        // Bridge 1.4: an API the official app declares, through the proxy of the service.
        case "net.request":
            guard let api = params["api"] as? String, let verb = params["method"] as? String, let path = params["path"] as? String,
                  api.count <= 32, verb.count <= 8, path.count <= 1024 else { throw AppBridgeError("unsupported", Strings.Bridge.netRequest) }
            var body: [String: JSONValue] = ["api": .string(api), "method": .string(verb.uppercased()), "path": .string(path)]
            if let given = params["body"], !(given is NSNull) { body["body"] = JSONValue(any: given) }
            let sent = body
            return try await call { try await self.requireOpening().net(sent).any }
        case "clipboard.writeText":
            guard let text = params["text"] as? String else { throw AppBridgeError("unsupported", "text is required") }
            guard text.count <= 10_000 else { throw AppBridgeError.tooLarge }
            UIPasteboard.general.string = text
            return true
        case "bot.sendData":
            guard let data = params["data"] as? String, !data.isEmpty else { throw AppBridgeError("unsupported", "data is required") }
            guard data.utf8.count <= 4096 else { throw AppBridgeError("too_large", Strings.Error.messageTooLong) }
            guard let sendData = onBotSendData else { throw AppBridgeError("forbidden", Strings.Bots.webAppOpenFailed) }
            // Once: the app closes with it, and a second call meanwhile sends nothing more.
            onBotSendData = nil
            do { try await sendData(data) } catch { onBotSendData = sendData; throw error }
            dismiss(animated: true)
            return true
        case "diagnostics.error":
            return true
        // Bridge 1.5: Zeyt's camera reads one QR code and the official app gets only its text.
        case "qr.scan":
            guard opened.app.isOfficial else { throw AppBridgeError.unsupported }
            let hint = params["text"]
            guard hint == nil || hint is NSNull || (hint as? String).map({ !$0.contains("\n") && $0.count <= 100 }) == true else {
                throw AppBridgeError("unsupported", Strings.Bridge.qrText)
            }
            guard !scanningQR else { throw AppBridgeError("conflict", Strings.Bridge.qrBusy) }
            scanningQR = true
            defer { scanningQR = false }
            let line = (hint as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? Strings.Bridge.qrHint
            let text = try await AppQRScanController.scan(from: self, hint: line, appName: opened.app.version.manifest.name)
            return ["text": text.map { $0 as Any } ?? NSNull()]
        default:
            throw AppBridgeError.unsupported
        }
    }

    /// Who is in the app (bridge 1.2 `context.present`): IDs in it, in the
    /// order they came, as the live stream says; until it says, only I — I am here.
    private func here(_ ids: [String]) -> [String] { ids.isEmpty ? opened?.appUser.map { [$0] } ?? [] : ids }

    /// card.set: the line under the app's name in the chat and whose turn it is —
    /// `turn` is `"others"` or up to 20 people by their IDs in the app. Only an instance in a chat; the chat checks that
    /// the person may write there. At most one card a second goes: a newer call takes the place of one still waiting,
    /// and the calls it replaced answer with it.
    private func setCard(_ opened: AppOpened, _ params: [String: Any]) async throws -> Any {
        guard card != nil, !previewing, opened.contextKind == "chat" else { throw AppBridgeError("forbidden", Strings.Bridge.cardChatOnly) }
        let given = params["text"].flatMap { $0 is NSNull ? nil : $0 }
        let text = (given as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if given != nil {
            guard let text, !text.isEmpty, text.count <= AppCard.textLimit,
                  !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw AppBridgeError("unsupported", Strings.Bridge.cardText(AppCard.textLimit))
            }
        }
        let turn = params["turn"].flatMap { $0 is NSNull ? nil : $0 }
        let others = turn as? String == "others"
        var people: [String] = []
        if let turn, !others {
            guard let list = turn as? [Any], list.count <= AppCard.turnLimit else { throw AppBridgeError("unsupported", Strings.Bridge.turn(AppCard.turnLimit)) }
            for item in list {
                guard let id = item as? String, !id.isEmpty, id.count <= 64 else { throw AppBridgeError("unsupported", Strings.Bridge.turn(AppCard.turnLimit)) }
                if !people.contains(id) { people.append(id) }
            }
        }
        return try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Any, Error>) in
            var replies = cardNext?.replies ?? []
            replies.append(reply)
            cardNext = CardCall(text: text, turn: people, others: others, replies: replies)
            if cardTask == nil { sendCards() }
        }
    }

    private func sendCards() {
        guard let card else { return }
        cardTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let wait = self.cardSentAt + 1 - Date().timeIntervalSince1970
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard !Task.isCancelled, let call = self.cardNext else { break }
                self.cardNext = nil
                self.cardSentAt = Date().timeIntervalSince1970
                let result: Result<Any, Error>
                do { try await card(call.text, call.turn, call.others); result = .success(true) }
                catch let error as ChatError {
                    let code = ["0": "offline", "400": "unsupported", "403": "forbidden", "404": "not_found", "429": "rate_limited"][String(error.code)] ?? "internal"
                    result = .failure(AppBridgeError(code, error.message))
                } catch { result = .failure(AppBridgeError("internal")) }
                for reply in call.replies { reply.resume(with: result) }
            }
            self?.cardTask = nil
        }
    }

    private func requireOpening() throws -> AppOpening {
        guard let opening else { throw AppBridgeError("internal") }
        return opening
    }

    /// Service errors reach the app as bridge codes (`conflict`, `forbidden`, `rate_limited`…).
    private func call(_ body: () async throws -> Any) async throws -> Any {
        do { return try await body() } catch let error as AppsError { throw AppBridgeError(error.code, error.message) }
    }

    /// As `call`, typed; the chat's own errors (a context token it would not give) become `offline` or `internal`.
    private func bridged<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let error as AppsError { throw AppBridgeError(error.code, error.message) }
        catch let error as ChatError { throw AppBridgeError(error.code == 0 ? "offline" : "internal", error.message) }
    }

    private func popup(_ params: [String: Any]) async -> Any {
        let given = (params["buttons"] as? [[String: Any]] ?? []).prefix(3)
        let buttons = given.isEmpty ? [["id": "ok", "text": "OK"]] : Array(given)
        let message = (params["message"] as? String).map { String($0.prefix(500)) }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: dialogTitle, message: message, preferredStyle: .alert)
            for button in buttons {
                let kind = button["type"] as? String
                let style: UIAlertAction.Style = kind == "destructive" ? .destructive : kind == "cancel" ? .cancel : .default
                let id = button["id"] as? String ?? ""
                alert.addAction(UIAlertAction(title: (button["text"] as? String).map { String($0.prefix(40)) } ?? "OK", style: style) { _ in
                    continuation.resume(returning: id)
                })
            }
            present(alert, animated: true)
        }
    }

    /// Native windows say whose they are: an app cannot pass one off as Pairx's.
    private var dialogTitle: String { Strings.Apps.dialogTitle(opened?.app.version.manifest.name ?? Strings.Moderation.app, opened?.app.isOfficial == true ? Brand.app : Strings.Apps.userCodeLower) }

    /// «Pairx» with the blue check: drawn by Pairx outside the page, so no app can draw or fake it.
    static func officialMark(size: CGFloat = 12) -> NSAttributedString {
        let text = NSMutableAttributedString(string: Brand.app + " ", attributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: UIColor.pairxMuted])
        if let seal = UIImage(systemName: "checkmark.seal.fill")?.withTintColor(.systemBlue, renderingMode: .alwaysOriginal) {
            let attachment = NSTextAttachment(image: seal)
            attachment.bounds = CGRect(x: 0, y: -2, width: size + 1, height: size + 1)
            text.append(NSAttributedString(attachment: attachment))
        }
        return text
    }

    // MARK: Bridge 1.1: the person, the chat, sharing and links

    private func startParam(_ params: [String: Any]) throws -> String? {
        guard let value = params["start_param"] else { return nil }
        guard let start = value as? String, AppRef.isStart(start) else { throw AppBridgeError("unsupported", Strings.Bridge.startParam) }
        return start
    }

    /// The name the service signed into the launch token (the account's), or the account's name as the app knows it.
    private func selfName(_ opened: AppOpened) -> String {
        AppLaunchToken.name(opened.launchToken) ?? AppsRuntime.shared.profileName
    }

    /// The person's photo as a 128-point JPEG `data:` URL, read once per opening; nil without one.
    private func selfPhoto() async -> String? {
        if let profilePhoto { return profilePhoto }
        var photo: String?
        if let session = ChatRuntime.shared.session, let bridge = session.bridge,
           let source = try? await bridge.avatar(account: session.config.account), let image = Self.image(dataURL: source) {
            let side: CGFloat = 128
            let scale = max(side / max(image.size.width, 1), side / max(image.size.height, 1))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
                image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
            }
            photo = square.jpegData(compressionQuality: 0.85).map { "data:image/jpeg;base64," + $0.base64EncodedString() }
        }
        profilePhoto = .some(photo)
        return photo
    }

    private static func image(dataURL: String) -> UIImage? {
        guard dataURL.hasPrefix("data:image/"), let comma = dataURL.firstIndex(of: ","), dataURL[..<comma].hasSuffix(";base64"),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else { return nil }
        return UIImage(data: data)
    }

    /// chat.members, only in a chat and with the permission (granted before the app ran).
    private func requireMembers(_ opened: AppOpened) throws -> (ChatStore, String) {
        guard opened.contextKind == "chat", !previewing, opened.app.version.manifest.permissions.contains("chat.members"),
              let chat, let store = ChatRuntime.shared.session?.store else {
            throw AppBridgeError("forbidden", Strings.Bridge.members)
        }
        return (store, chat)
    }

    /// A page of the chat's members as the app sees them: its IDs, from the service by account, and the names this device
    /// shows. The names go only to the page.
    private func members(_ opened: AppOpened, cursor: String?) async throws -> (members: [[String: String]], cursor: String?) {
        let (store, chat) = try requireMembers(opened)
        let page: AppChatMembers
        do { page = try await store.appMembers(chat, cursor: cursor) } catch let error as ChatError {
            throw AppBridgeError(error.code == 0 ? "offline" : error.code == 404 ? "not_found" : "internal", error.message)
        }
        let unknown = Set(page.members.filter { !$0.isSelf }.compactMap(\.account)).subtracting(memberIDs.keys)
        if !unknown.isEmpty {
            let accounts = Array(unknown)
            let found = try await bridged { () async throws -> [String: String] in
                guard let tokens = self.chatTokens else { return try await self.backend.people(context: opened.contextID, accounts: accounts, chatToken: nil) }
                return try await tokens.use { token in try await self.backend.people(context: opened.contextID, accounts: accounts, chatToken: token) }
            }
            memberIDs.merge(found) { $1 }
        }
        let own = selfName(opened)
        let members: [[String: String]] = page.members.compactMap { member in
            if member.isSelf { return opened.appUser.map { ["id": $0, "name": own] } }
            guard let account = member.account, let id = memberIDs[account] else { return nil }
            return ["id": id, "name": member.name]
        }
        for member in members { if let id = member["id"] { memberNames[id] = member["name"] } }
        return (members, page.cursor)
    }

    /// Names of IDs the app has: read page by page until every one is named or the chat ends (2 000 people at most).
    private func names(_ opened: AppOpened, _ ids: [String]) async throws -> [String: String] {
        _ = try requireMembers(opened)
        var pages = 0
        while !memberScan.done, !Set(ids).isSubset(of: memberNames.keys), pages < 40 {
            let page = try await members(opened, cursor: memberScan.cursor)
            memberScan = (page.cursor, page.cursor == nil)
            pages += 1
        }
        return memberNames.filter { ids.contains($0.key) }
    }

    /// share.toChat: Pairx's own picker, then a new instance of this app in the chat picked; the person stays here.
    private func share(_ opened: AppOpened, start: String?) async throws -> Bool {
        guard !previewing, opened.contextKind != "preview" else { throw AppBridgeError("forbidden", Strings.Bridge.unsent) }
        guard picking == nil else { throw AppBridgeError("rate_limited", Strings.Bridge.pickerOpen) }
        guard let session = ChatRuntime.shared.session, session.store.appsSupported else { throw AppBridgeError("offline", Strings.Bridge.chatsOffline) }
        let name = opened.app.version.manifest.name
        let choice: Conversation?? = await withCheckedContinuation { continuation in
            let sheet = UIHostingController(rootView: AnyView(EmptyView()))
            var answered = false
            picking = { [weak self, weak sheet] choice in
                guard !answered else { return }
                answered = true
                self?.picking = nil
                if let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed { sheet.dismiss(animated: true) }
                continuation.resume(returning: choice)
            }
            sheet.rootView = AnyView(ForwardPicker(session: session, title: Strings.Apps.sendNamed(name), allows: { session.store.canSendApp(to: $0) }) { [weak self] chat in
                self?.picking?(.some(chat))
            } cancel: { [weak self] in self?.picking?(nil) }
                .environment(\.colorScheme, traitCollection.userInterfaceStyle == .dark ? .dark : .light))
            sheet.sheetPresentationController?.detents = [.medium(), .large()]
            sheet.sheetPresentationController?.prefersGrabberVisible = true
            // Swiped away: closed without a chat.
            sheet.presentationController?.delegate = self
            // Refused by the system the sheet never answered, and every later «Поделиться» found the picker open.
            if isCovered { picking?(nil) } else { whenFree { [weak self] in self?.present(sheet, animated: true) } }
        }
        guard case .some(let target) = choice else { return false }
        do {
            try await session.store.sendApp(AppRef(id: opened.app.id, name: opened.app.name, start: start), to: target)
        } catch let error as ChatError {
            throw AppBridgeError(error.code == 0 ? "offline" : "forbidden", error.message)
        }
        toast(Strings.Apps.sentTo(target?.name ?? Strings.ChatList.notes))
        return true
    }

    /// links.openApp: this app goes, the other opens on its own for the person, as a link `zeyt.me/app/<id>?start=` does.
    private func openApp(_ app: String, start: String?) async throws -> Bool {
        guard !previewing else { throw AppBridgeError("forbidden", Strings.Bridge.previewNoOpen) }
        _ = try await bridged { try await self.backend.app(app) }
        let dark = traitCollection.userInterfaceStyle == .dark
        // Answered first; the page goes with this container.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let presenter = self.presentingViewController else { return }
            self.dismiss(animated: true) { AppsRuntime.shared.open(appID: app, start: start, dark: dark, from: presenter) }
        }
        return true
    }
}

extension AppContainerController: UIAdaptivePresentationControllerDelegate {
    /// The chat picker swiped away: share.toChat answers false.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        picking?(nil)
    }
}

extension AppContainerController: AppSandboxDialogs {
    func alert(_ message: String, sandbox: AppSandbox) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let alert = UIAlertController(title: dialogTitle, message: String(message.prefix(500)), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default) { _ in continuation.resume() })
            present(alert, animated: true)
        }
    }

    func confirm(_ message: String, sandbox: AppSandbox) async -> Bool {
        await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: dialogTitle, message: String(message.prefix(500)), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in continuation.resume(returning: false) })
            alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default) { _ in continuation.resume(returning: true) })
            present(alert, animated: true)
        }
    }

    func prompt(_ message: String, defaultText: String?, sandbox: AppSandbox) async -> String? {
        await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: dialogTitle, message: String(message.prefix(500)), preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in continuation.resume(returning: nil) })
            alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default) { [weak alert] _ in continuation.resume(returning: alert?.textFields?.first?.text ?? "") })
            present(alert, animated: true)
        }
    }
}

/// Reasons of a complaint, as the service takes them (`POST /{app}/report`).
enum AppReport {
    static var reasons: [(id: String, title: String)] { [
        ("spam", Strings.Chat.reportSpam), ("fraud", Strings.Apps.reportFraud), ("abuse", Strings.Apps.reportAbuse),
        ("age", Strings.Apps.reportAge), ("illegal", Strings.Apps.reportIllegal), ("other", Strings.Chat.reportOther),
    ] }
}

private final class AppToastLabel: UILabel {
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16))) }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 32, height: size.height + 20)
    }
}

private extension UIColor {
    /// `#RRGGBB` from a manifest.
    convenience init?(appHex hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    func appHex(_ traits: UITraitCollection) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

/// The author's privacy policy over the consent question; tells once, however it is closed (the button or a swipe).
private final class PolicyReader: SFSafariViewController {
    var closed: (() -> Void)?
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        let tell = closed
        closed = nil
        tell?()
    }
}
