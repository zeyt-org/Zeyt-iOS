import Foundation
import WebKit

/// Native windows the app may ask for; the host shows them with the app's name. Without a host they are refused.
@MainActor public protocol AppSandboxDialogs: AnyObject {
    func alert(_ message: String, sandbox: AppSandbox) async
    func confirm(_ message: String, sandbox: AppSandbox) async -> Bool
    func prompt(_ message: String, defaultText: String?, sandbox: AppSandbox) async -> String?
}

/// One open app: a web view that reaches nothing but its own bundle.
///
/// Layers, each closing what the others do not: a non-persistent data store per opening; lockdown mode (the only
/// public way to switch WebRTC off in WebKit); a content rule list blocking every load but the app's scheme (DNS
/// prefetch and preconnect obey it, not CSP); CSP in the header and as the first `<meta>`; navigation limited to
/// the first load; every permission denied.
@MainActor public final class AppSandbox: NSObject {
    public let webView: WKWebView
    public let contextID: String
    public let entryURL: URL
    public weak var dialogs: AppSandboxDialogs?
    public var onTerminate: (() -> Void)?
    /// Navigations and windows the sandbox refused, newest last; for tests and diagnostics.
    public private(set) var refused: [URL] = []

    private let handler: AppBridgeHandler
    private var loaded = false

    /// `contextID` is the host of the app's origin: lowercase letters, digits and dashes.
    public static func make(bundle: AppBundle, contextID: String, seed: [String: Any] = [:],
                            handler: AppBridgeHandler) async throws -> AppSandbox {
        guard contextID.range(of: #"^[a-z0-9][a-z0-9-]{0,62}$"#, options: .regularExpression) != nil else {
            throw AppBridgeError("internal", "bad context id")
        }
        let rules = try await BlockRules.shared.list()
        return AppSandbox(bundle: bundle, contextID: contextID, seed: seed, handler: handler, rules: rules)
    }

    /// Compiles the block list while the opening still waits for the service. Nothing of an app is loaded.
    public static func warm() async { _ = try? await BlockRules.shared.list() }

    private init(bundle: AppBundle, contextID: String, seed: [String: Any], handler: AppBridgeHandler, rules: WKContentRuleList) {
        self.contextID = contextID
        self.handler = handler
        entryURL = URL(string: "\(SandboxPolicy.scheme)://\(contextID)/\(bundle.entry)")!

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.isLockdownModeEnabled = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Safe Browsing would send hashes of the app's URLs to a third party.
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        configuration.setURLSchemeHandler(SchemeHandler(bundle: bundle, host: contextID), forURLScheme: SandboxPolicy.scheme)
        #if os(iOS)
        configuration.dataDetectorTypes = []
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsPictureInPictureMediaPlayback = false
        configuration.allowsAirPlayForMediaPlayback = false
        #endif
        let content = configuration.userContentController
        content.add(rules)
        content.addUserScript(WKUserScript(source: SandboxPolicy.bridgeScript(seed: seed), injectionTime: .atDocumentStart,
                                           forMainFrameOnly: true, in: .page))
        let proxy = MessageProxy()
        content.addScriptMessageHandler(proxy, contentWorld: .page, name: "pairx")

        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        webView.allowsLinkPreview = false
        super.init()
        proxy.sandbox = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    public func load() {
        guard !loaded else { return }
        webView.load(URLRequest(url: entryURL))
    }

    /// Sends `{event, data}` to the page's `pairx.on(event, …)` listeners.
    public func emit(_ event: String, data: Any? = nil) async {
        let message: [String: Any] = ["event": event, "data": data ?? NSNull()]
        _ = try? await webView.callAsyncJavaScript("window.__pairxEvent(message)", arguments: ["message": message],
                                                   in: nil, contentWorld: .page)
    }

    public func close() {
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    fileprivate func receive(_ message: WKScriptMessage) async -> Any? {
        guard let parsed = BridgeRequest.parse(message.body) else { return nil }
        let request: BridgeRequest
        switch parsed {
        case .failure(let error):
            let id = ((message.body as? [String: Any])?["id"] as? NSNumber)?.intValue ?? 0
            return BridgeRequest.reply(id: id, error: error)
        case .success(let value): request = value
        }
        // Frames of other origins, and about:blank frames of the app itself, never speak for the app.
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == SandboxPolicy.scheme, origin.host == contextID else {
            return BridgeRequest.reply(id: request.id, error: .forbidden)
        }
        if request.method == "app.supports" {
            let name = request.params["name"] as? String ?? ""
            return BridgeRequest.reply(id: request.id, result: name == "app.supports" || handler.methods.contains(name))
        }
        guard handler.methods.contains(request.method) else { return BridgeRequest.reply(id: request.id, error: .unsupported) }
        do {
            return BridgeRequest.reply(id: request.id, result: try await handler.handle(method: request.method, params: request.params, sandbox: self))
        } catch let error as AppBridgeError {
            return BridgeRequest.reply(id: request.id, error: error)
        } catch {
            return BridgeRequest.reply(id: request.id, error: AppBridgeError("internal"))
        }
    }

    private func refuse(_ url: URL?) {
        refused.append(url ?? URL(string: "about:unknown")!)
    }
}

extension AppSandbox: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.isLockdownModeEnabled = true
        let url = action.request.url
        guard let frame = action.targetFrame else { refuse(url); return (.cancel, preferences) }
        if frame.isMainFrame {
            if !loaded, url == entryURL { loaded = true; return (.allow, preferences) }
            // Moving within the same document (`#section`) is not a navigation away.
            if let url, let current = webView.url, url.absoluteString.split(separator: "#").first == current.absoluteString.split(separator: "#").first,
               url.fragment != nil { return (.allow, preferences) }
            refuse(url)
            return (.cancel, preferences)
        }
        // Frames with a source are blocked by CSP; empty ones cannot load anything either.
        if url?.scheme == "about" { return (.allow, preferences) }
        refuse(url)
        return (.cancel, preferences)
    }

    public func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        (.cancelAuthenticationChallenge, nil)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onTerminate?()
    }
}

extension AppSandbox: WKUIDelegate {
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        refuse(action.request.url)
        return nil
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async {
        guard frame.isMainFrame else { return }
        await dialogs?.alert(message, sandbox: self)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard frame.isMainFrame, let dialogs else { return false }
        return await dialogs.confirm(message, sandbox: self)
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                        initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard frame.isMainFrame, let dialogs else { return nil }
        return await dialogs.prompt(prompt, defaultText: defaultText, sandbox: self)
    }

    // The completion form on purpose: Swift names the async one differently, and a method that does not match is
    // silently never called, which would let WebKit ask the person instead of refusing.
    public func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    #if os(iOS)
    public func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                        initiatedByFrame frame: WKFrameInfo,
                        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    // No menu, no link preview (both could open the link outside the delegate). The completion form, as above.
    public func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                        completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) {
        completionHandler(nil)
    }

    /// iOS 18.4+ asks here before a file picker; earlier systems show it without asking.
    @available(iOS 18.4, *)
    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        nil
    }
    #else
    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        nil
    }
    #endif
}

/// The content controller keeps its handlers strongly; the sandbox must not be kept by its own web view.
private final class MessageProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var sandbox: AppSandbox?

    @MainActor func userContentController(_ controller: WKUserContentController,
                                          didReceive message: WKScriptMessage) async -> (Any?, String?) {
        (await sandbox?.receive(message), nil)
    }
}

/// Serves the bundle of one opening at `pairx-app://<context>/…`; anything else is 404.
private final class SchemeHandler: NSObject, WKURLSchemeHandler {
    let bundle: AppBundle
    let host: String

    init(bundle: AppBundle, host: String) {
        self.bundle = bundle
        self.host = host
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.scheme == SandboxPolicy.scheme, url.host == host,
              let file = bundle.file(at: url.path) else {
            let url = task.request.url ?? URL(string: "\(SandboxPolicy.scheme)://\(host)/")!
            task.didReceive(HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1",
                                            headerFields: ["Content-Length": "0", "Cache-Control": "no-store"])!)
            task.didReceive(Data())
            task.didFinish()
            return
        }
        let data = file.mimeType == "text/html" ? SandboxPolicy.prepareHTML(file.data) : file.data
        let served = AppBundle.File(data: data, mimeType: file.mimeType)
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                        headerFields: SandboxPolicy.headers(for: served))!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// The block list is compiled once per process.
@MainActor private final class BlockRules {
    static let shared = BlockRules()
    private var compiled: WKContentRuleList?
    private var compiling: Task<Void, Error>?

    /// An opening that comes while the list is being compiled waits for the same one.
    func list() async throws -> WKContentRuleList {
        if let compiled { return compiled }
        let task: Task<Void, Error>
        if let compiling { task = compiling } else {
            task = Task { self.compiled = try await self.compile() }
            compiling = task
        }
        defer { compiling = nil }
        try await task.value
        guard let compiled else { throw AppBridgeError("internal", "content rules") }
        return compiled
    }

    private func compile() async throws -> WKContentRuleList {
        let store = WKContentRuleListStore.default()!
        return try await withCheckedThrowingContinuation { continuation in
            store.compileContentRuleList(forIdentifier: SandboxPolicy.blockRulesIdentifier,
                                         encodedContentRuleList: SandboxPolicy.blockRules) { list, error in
                if let list { continuation.resume(returning: list) }
                else { continuation.resume(throwing: error ?? AppBridgeError("internal", "content rules")) }
            }
        }
    }
}
