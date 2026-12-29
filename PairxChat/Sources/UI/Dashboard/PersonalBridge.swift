#if canImport(ExpoModulesCore)
import ExpoModulesCore
#endif
import SwiftUI

struct PersonalResource<T: Decodable>: Decodable {
    let data: T?
    let loading, fetching: Bool
    let error: String
}
struct PersonalFriend: Decodable, Identifiable { let id, name: String; let authorized: Bool }
struct PersonalPrivacy: Decodable { let allow_marking: Bool }
struct PersonalSnapshot: Decodable {
    let dashboard: DashboardSnapshot
    let screen, scenario, group: String
    let visible, logoutBusy, refreshing: Bool
    let bottom: Double
    let scrollRequest, page, avatarRevision: Int
    let friends: [PersonalFriend]
    let avatar: String?
    let avatarError: String
    let privacy: PersonalResource<PersonalPrivacy>
    /// The social side of the profile. Only the native shell fills these; the React Native host sends none of them.
    var username: String? = nil
    var friendCode: String? = nil
    var incoming: Int? = nil
    /// The day I joined and my description (`account/profile`); nil until read. `detailsFailed`: the read failed with nothing shown.
    var details: ProfileDetails? = nil
    var detailsFailed = false
    private enum CodingKeys: String, CodingKey {
        case dashboard, screen, scenario, group, visible, logoutBusy, refreshing, bottom, scrollRequest, page, avatarRevision, friends, avatar, avatarError, privacy, username, friendCode, incoming
    }
}
extension [String] {
    /// A page of a navigation stack, once: a double tap on its row asked for it twice, and «Назад» came back to the same page.
    mutating func push(_ route: String) { if last != route { append(route) } }
}
@MainActor final class PersonalPresentation: ObservableObject {
    @Published var snapshot: PersonalSnapshot
    @Published var path: [String] = []
    /// The profile's buttons in the bar over the tabs (AppShell.RootStack) and what they open.
    let bar = ProfileBarState()
    var send: (String, String, Any?) -> Void = { _, _, _ in }
    /// The native app's own account page; the React Native host leaves it nil and keeps the older summary.
    var accountPage: (() -> AnyView)?
    /// The native app's username editor; without it the username row opens the friends screen, as before.
    var usernamePage: (() -> AnyView)?
    /// The friends screen as a page of the profile, pushed as «Мой профиль» is; without it the tile opens it over everything.
    var friendsPage: (() -> AnyView)?
    /// A code from a friend's QR link, waiting for the friends page to type it into its add sheet.
    var addFriend: String?
    /// Renames the account from the profile's editor; nil when it is saved, else what went wrong. The React Native host
    /// has none, and the editor then shows the name without a field.
    var rename: ((String) async -> String?)?
    /// Saves my profile's description; nil when it is saved, else what went wrong. Without it the editor has no description.
    var saveDescription: ((String) async -> String?)?
    /// Reads my profile's details again (the «Повторить» under a failed read).
    var reloadDetails: (() -> Void)?
    /// The account row's value (how the person signs in), when the host knows it.
    @Published var accountSummary: String?
    private let sections: [String: DashboardPresentation]
    var section: String { path.last ?? "overview" }
    init(_ snapshot: PersonalSnapshot) {
        self.snapshot = snapshot
        sections = Dictionary(uniqueKeysWithValues: ["notifications", "appearance", "help"].map { section in
            var value = snapshot.dashboard; value.section = section; value.notice = ""
            return (section, DashboardPresentation(value))
        })
        // Each section speaks as its own page: a change sent a moment after the page was left still reaches the host as that page's.
        for (section, child) in sections { child.send = { [weak self] action, value in self?.action(action, value, as: section) } }
    }
    /// Opens a page over the one shown; a second tap while it comes in does not put it there twice.
    func push(_ route: String) { path.push(route) }
    func dashboard(_ section: String) -> DashboardPresentation { sections[section]! }
    func apply(_ snapshot: PersonalSnapshot) {
        self.snapshot = snapshot
        for (section, child) in sections {
            var value = snapshot.dashboard; value.section = section; value.notice = ""
            child.snapshot = value
        }
    }
    /// `page` sends the action as another page's: «Мой профиль» shares and names as the overview did, where the hosts
    /// expect it.
    /// While a photo is being saved the theme still changes and pages still open: the host holds only what must wait.
    func action(_ action: String, _ value: Any? = nil, as page: String? = nil) {
        guard snapshot.dashboard.active else { return }
        if snapshot.dashboard.haptics && action != "refresh" { UISelectionFeedbackGenerator().selectionChanged() }
        send(page ?? section, action, value)
    }
    func routeChanged() { send(section, "section", section) }
    /// Sets (a base64 JPEG) or removes the avatar from the profile header. Both hosts still receive it as the action
    /// of the avatar section, which no longer has a page of its own. False when nothing was sent.
    func setAvatar(_ image: String?) -> Bool {
        guard snapshot.dashboard.active, !snapshot.dashboard.busy else { return false }
        if snapshot.dashboard.haptics { UISelectionFeedbackGenerator().selectionChanged() }
        send("avatar", "avatar", image)
        return true
    }
}
// React Native mounts this view; the native app has no Expo and composes the screen directly.
#if canImport(ExpoModulesCore)
final class PairxPersonalView: ExpoView {
    let onAction = EventDispatcher()
    private var model: PersonalPresentation?
    private var controller: UIHostingController<PersonalRoot>?
    required init(appContext: AppContext? = nil) { super.init(appContext: appContext) }
    func apply(_ json: String) {
        guard let snapshot = try? JSONDecoder().decode(PersonalSnapshot.self, from: Data(json.utf8)) else { return }
        if snapshot.dashboard.account != model?.snapshot.dashboard.account || snapshot.screen != model?.snapshot.screen || snapshot.dashboard.preview != model?.snapshot.dashboard.preview {
            detach(); controller?.view.removeFromSuperview()
            let presentation = PersonalPresentation(snapshot)
            presentation.send = { [weak self] section, action, value in
                var body: [String: Any] = ["account": snapshot.dashboard.account, "screen": snapshot.screen, "section": section, "action": action]
                if let value { body["value"] = value } else if action == "avatar" { body["value"] = NSNull() }
                self?.onAction(body)
            }
            model = presentation
            let host = UIHostingController(rootView: PersonalRoot(model: presentation))
            if #available(iOS 16.4, *) { host.safeAreaRegions = .keyboard }
            host.view.backgroundColor = .clear
            controller = host; addSubview(host.view)
        } else { model?.apply(snapshot) }
        attach(); setNeedsLayout()
    }
    override func layoutSubviews() { super.layoutSubviews(); controller?.view.frame = bounds }
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { attach() } }
    override func didMoveToSuperview() { super.didMoveToSuperview(); if superview == nil { detach() } }
    private func attach() {
        guard window != nil, let controller, controller.parent == nil else { return }
        var responder: UIResponder? = next
        while let current = responder {
            if let parent = current as? UIViewController { parent.addChild(controller); controller.didMove(toParent: parent); return }
            responder = current.next
        }
    }
    private func detach() { controller?.dismiss(animated: false); controller?.willMove(toParent: nil); controller?.removeFromParent() }
}
#endif
