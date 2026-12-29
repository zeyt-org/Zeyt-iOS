import Combine
import SwiftUI

/// The screens' side of FilesStore: one per account, alive while the app is,
/// so the profile's row knows the state without opening «Файлы». The demonstration gets FilesDemo, the account the
/// system's File Provider (FilesSystemBackend).
@MainActor final class FilesPresentation: ObservableObject {
    let store: FilesStore
    /// Shared folders: read with the list while a screen of «Файлы» is open.
    let shares: FilesShareStore
    /// «Две версии»: read with the shared folders, their cards in «Требует внимания».
    let two: FilesTwoStore
    /// The overview's state line is on screen: the capsule would say the same twice.
    @Published var lineInView = false
    /// «Две версии»: the comparison or the list of pairs over the overview (FilesTwoCards asks for them).
    @Published var twoComparing: FilesTwoPair?
    @Published var twoListing = false
    private var shareTicker: Task<Void, Never>?
    private static var made: (key: String, value: FilesPresentation)?
    /// What the chat's last `ready` announced (AppKeys.features): a store made later starts from it.
    private static var features: Set<String> = []

    static func shared(preview: Bool) -> FilesPresentation {
        let key = preview ? "preview" : "account"
        if let made, made.key == key { return made.value }
        let backend: FilesBackend = preview ? FilesDemo(two: true) : FilesSystemBackend(client: AppSession.shared.client)
        // `--files-state=offline|error|waiting` (FilesCheck): the demonstration shows that scene, for a check's screenshots.
        if let demo = backend as? FilesDemo, let state = FilesSetup.stateForCheck { demo.force(state) }
        // Copies of earlier versions an earlier run left (a preview open when the app was closed).
        if !preview, let versions = FilesShared.versions() { try? FileManager.default.removeItem(at: versions) }
        let shareBackend: FilesShareBackend = preview ? FilesShareDemo() : FilesShareSystem()
        let files = FilesStore(preview: preview, backend: backend)
        let shares = FilesShareStore(preview: preview, backend: shareBackend)
        let two = FilesTwoStore(backend: preview ? FilesTwoDemo() : FilesTwoSystem(), files: files, shares: shares,
                                defaults: preview ? UserDefaults(suiteName: "files-two-demo") ?? .standard : .standard)
        let value = FilesPresentation(store: files, shares: shares, two: two)
        value.store.serves(features)
        made = (key, value)
        return value
    }
    /// The chat's `ready.features`: the way in shows only once the server has the storage.
    static func serves(_ next: Set<String>) {
        features = next
        made?.value.store.serves(next)
        // At every `ready` of the account (the app's start, a new connection): the mark on copies in its language.
        Task { await FilesShareSystem.giveCopyLabel() }
    }
    /// Sign-out: the next account starts anew.
    static func forget() { made = nil }

    private init(store: FilesStore, shares: FilesShareStore, two: FilesTwoStore) {
        self.store = store
        self.shares = shares
        self.two = two
        store.onChange = { [weak self] in self?.objectWillChange.send() }
        shares.onChange = { [weak self] in self?.objectWillChange.send() }
        two.onChange = { [weak self] in self?.objectWillChange.send() }
        // Another language in the app: the mark on copies follows it (AppLanguage.didChange).
        if !store.preview {
            language = NotificationCenter.default.addObserver(forName: AppLanguage.didChange, object: nil, queue: .main) { _ in
                Task { await FilesShareSystem.giveCopyLabel() }
            }
        }
    }
    private var language: NSObjectProtocol?

    /// The profile's row is shown: when «Файлы» are on, its line is read once.
    func peek() { if store.isOn, store.loading { store.refresh() } }

    /// Where the files are, for thumbnails and the preview; nil in the demonstration.
    @Published private(set) var root: URL?
    func url(_ entry: FilesEntry) -> URL? { root.map { entry.id.isEmpty ? $0 : $0.appendingPathComponent(entry.id) } }
    /// A screen of «Файлы» opens: the list is read, and copies of earlier versions an earlier visit left go.
    func appear() {
        store.setActive(true)
        if shareTicker == nil {
            shareTicker = Task { [weak self] in
                while !Task.isCancelled {
                    if let self, self.store.phase == .ready { self.shares.refresh(); await self.two.refresh() }
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                }
            }
        }
        guard !store.preview else { return }
        // «Файлы» may have been switched on since the last `ready`: the extension gets the mark on copies now.
        Task { await FilesShareSystem.giveCopyLabel() }
        if root == nil, store.isOn { Task { root = await FilesConnection.shared.root() } }
    }
    func disappear() {
        store.setActive(false)
        // The last screen of «Файлы» went: no more reading of the shares until one opens again.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !self.store.isActive else { return }
            self.shareTicker?.cancel(); self.shareTicker = nil
        }
    }

    /// The system Files app, where the person allows the place (FilesPhase.hidden).
    /// The chat with a person, from «Файлы» (a key that changed is compared there): the chats' tab, then the dialog. nil
    /// when there is no dialog with them.
    static func chatAction(account: String) -> (() -> Void)? {
        guard let id = ChatRuntime.shared.session?.store.conversations.first(where: { !$0.isGroup && $0.mobile_account_id == account })?.id
        else { return nil }
        return { AppNotifications.shared.openConversation(id) }
    }

    static func openFilesApp() {
        guard let url = URL(string: "shareddocuments://") else { return }
        UIApplication.shared.open(url)
    }

    // MARK: Words of the state

    var lineText: String {
        switch store.shownLine {
        case .off: return Strings.Files.offRow
        case .hidden: return Strings.Files.hiddenTitle
        case .joining: return Strings.Files.joining
        case .waiting: return Strings.Files.waitingTitle
        case .saved: return Strings.Files.allSaved
        case .saving(let n): return Strings.Files.saving(n)
        case .offline: return Strings.Files.offline
        case .unsaved(let n): return Strings.Files.notSaved(n)
        case .decide: return Strings.Files.decide
        case .checking(let n): return Strings.Files.checking(n)
        }
    }
    var lineIcon: String {
        switch store.shownLine {
        case .off: return "icloud"
        case .hidden: return "eye.slash"
        case .joining, .waiting: return "hourglass"
        case .saved: return "checkmark.icloud"
        case .saving: return "arrow.up.circle"
        case .offline: return "icloud.slash"
        case .unsaved: return "icloud.and.arrow.up"
        case .decide: return "exclamationmark.circle"
        case .checking: return "checkmark.shield"
        }
    }

    func stateText(_ entry: FilesEntry) -> String {
        switch entry.state {
        case .cloud: return Strings.Files.stateCloud
        case .saved: return store.isKept(entry) ? Strings.Files.kept : Strings.Files.stateSaved
        case .saving: return Strings.Files.stateSaving
        case .onlyHere(let why): return why.map { "\(Strings.Files.stateOnlyHere): \($0)" } ?? Strings.Files.stateOnlyHere
        case .checking: return Strings.Files.stateChecking
        case .decide: return Strings.Files.decide
        case .folder: return Strings.Files.folderItems(store.children(of: entry.id).count)
        }
    }

    func noticeText(_ notice: FilesStore.Notice) -> String {
        switch notice {
        case .deleted(let n): return n == 1 ? Strings.Files.deletedOne : Strings.Files.deleted(n)
        case .added(let n): return Strings.Files.added(n)
        case .restored: return Strings.Files.restored
        case .changedMeanwhile: return Strings.Files.restoreStale
        case .broughtBack: return Strings.Files.broughtBack
        case .freed: return Strings.Files.freed
        case .openFailed: return Strings.Files.openFailed
        case .failed: return Strings.Files.failed
        case .unanswered: return Strings.Files.unanswered
        }
    }

    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: value)
    }
    static func date(_ date: Date) -> String {
        let calendar = Calendar.current
        // «сегодня, 12:40», «вчера», «2 дек.».
        if calendar.isDateInToday(date) { return Strings.Files.todayAt(date.formatted(.dateTime.hour().minute().locale(AppLanguage.locale))) }
        if calendar.isDateInYesterday(date) { return Strings.Files.yesterday }
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated).locale(AppLanguage.locale))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year().locale(AppLanguage.locale))
    }
    /// «2 декабря»; the year only when it is not this one.
    static func day(_ date: Date) -> String {
        if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.wide).locale(AppLanguage.locale))
        }
        return date.formatted(.dateTime.day().month(.wide).year().locale(AppLanguage.locale))
    }
    /// «2 декабря, 23:58»; the year only when it is not this one.
    static func long(_ date: Date) -> String {
        if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.wide).hour().minute().locale(AppLanguage.locale))
        }
        return date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(AppLanguage.locale))
    }
}
