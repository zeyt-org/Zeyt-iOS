import UIKit

/// «Папки с чатами» in the profile's settings: the chat list's own sheet, opened over the profile.
@MainActor final class ChatFolderSettings: ObservableObject {
    static let shared = ChatFolderSettings()
    weak var list: PairxChatController?
    /// The server keeps folders for this account (`chat_list`, folders read); before that there is nothing to set up.
    @Published private(set) var available = false
    @Published private(set) var count = 0

    /// The list's new state, as it renders it: the profile's row follows.
    func update(_ state: ChatViewState?, from controller: PairxChatController) {
        guard controller === list else { return }
        // `chatList` goes false while the chats are in the background (another tab open): the folders read once stay.
        let available = state?.folders != nil || state?.chatList == true, count = state?.folders?.count ?? 0
        if available != self.available { self.available = available }
        if count != self.count { self.count = count }
    }
    func open() {
        // The chats stand in another tab, out of the window: the sheet goes over the window on screen.
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.flatMap(\.windows).first(where: \.isKeyWindow)
        guard let list, var top = window?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        list.presentFolders(from: top)
    }
}

/// Emits the same native actions as the list: (action, id, text).
typealias ChatFolderAction = (String, String, String) -> Void

func chatFolderJSON(id: String?, name: String, ids: [String], excludeMuted: Bool, excludeRead: Bool, rules: FolderRules? = nil) -> String {
    var value: [String: Any] = ["name": name, "conversation_ids": ids, "exclude_muted": excludeMuted, "exclude_read": excludeRead]
    if let id { value["folder_id"] = id }
    if let rules { value["rules"] = ["include_kinds": rules.include_kinds, "exclude_archived": rules.exclude_archived, "exclude_ids": rules.exclude_ids] as [String: Any] }
    guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "" }
    return String(decoding: data, as: UTF8.self)
}

/// "Папки с чатами": reorder, delete, create and edit folders.
final class ChatFoldersController: UITableViewController {
    private var folders: [ChatViewState.Folder]
    private var conversations: [PairxConversation]
    private let onAction: ChatFolderAction
    private static let limit = 10
    /// Ready-made folders asked for and not made yet, by name: a second tap on «Добавить» made the same one twice.
    private var adding: Set<String> = []
    private var problem = ""
    /// A new change begins: the same refusal again is said again.
    func changeBegins() { problem = "" }

    init(folders: [ChatViewState.Folder], conversations: [PairxConversation], onAction: @escaping ChatFolderAction) {
        self.folders = folders; self.conversations = conversations; self.onAction = onAction
        super.init(style: .insetGrouped)
        title = Strings.Folders.title
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        // Our own «Править»: the system's Edit button speaks the app's development language, English.
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: Strings.Common.editLong, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.setEditing(!self.isEditing, animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.tintColor = .pairxAccent
    }
    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        navigationItem.rightBarButtonItem?.title = editing ? Strings.Common.done : Strings.Common.editLong
        navigationItem.rightBarButtonItem?.style = editing ? .done : .plain
        // The brand blue of a prominent «Готово», as in the editor; «Править» keeps the bar's own colour.
        navigationItem.rightBarButtonItem?.tintColor = editing ? .pairxAccentFill : nil
    }
    func update(folders: [ChatViewState.Folder], conversations: [PairxConversation], error: String = "") {
        self.conversations = conversations
        // A change refused: said here, the list's own status line is under this sheet; what was taken off comes back.
        if error != problem {
            problem = error
            if !error.isEmpty {
                adding = []; self.folders = folders
                tableView.reloadData()
                let top = navigationController ?? self
                if top.presentedViewController == nil {
                    let alert = UIAlertController(title: Strings.Space.failed, message: error, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .cancel))
                    top.present(alert, animated: true)
                }
                return
            }
        }
        // While reordering, keep the local order until the server echoes it.
        let sameFolders = Set(folders.map(\.id)) == Set(self.folders.map(\.id))
        guard folders != self.folders, !(tableView.isEditing && sameFolders) else { return }
        self.folders = folders
        adding = []
        tableView.reloadData()
        (navigationController?.topViewController as? ChatFolderEditorController)?.update(conversations: conversations)
    }

    /// «Рекомендуемые папки»: ready-made folders by type, each added with one tap, while there is room and
    /// it is not made yet.
    private struct Preset {
        let name: String; let note: String; let kinds: [FolderKind]; let excludeRead: Bool
        func made(in folders: [ChatViewState.Folder]) -> Bool {
            folders.contains { $0.conversation_ids.isEmpty && $0.rules.kinds == Set(kinds) && $0.exclude_read == excludeRead && $0.rules.exclude_ids.isEmpty }
        }
        var json: String {
            chatFolderJSON(id: nil, name: String(name.utf16.prefix(12)) ?? name, ids: [], excludeMuted: false, excludeRead: excludeRead,
                           rules: FolderRules(include_kinds: kinds.map(\.rawValue), exclude_archived: true))
        }
    }
    private var presets: [Preset] {
        guard folders.count < Self.limit else { return [] }
        let communities = conversations.contains { $0.kind == "community" }
        var all = [
            Preset(name: Strings.Folders.presetUnread, note: Strings.Folders.presetUnreadNote, kinds: FolderKind.allCases, excludeRead: true),
            Preset(name: Strings.Folders.presetPersonal, note: Strings.Folders.presetPersonalNote, kinds: [.friends, .others], excludeRead: false),
            Preset(name: Strings.Folders.kindGroups, note: Strings.Folders.presetGroupsNote, kinds: [.groups], excludeRead: false),
        ]
        if communities { all.append(Preset(name: Strings.Folders.kindCommunities, note: Strings.Folders.presetCommunitiesNote, kinds: [.communities], excludeRead: false)) }
        return all.filter { !$0.made(in: folders) }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { presets.isEmpty ? 2 : 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section { case 0: return 1; case 1: return folders.count; default: return presets.count }
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section { case 1: return folders.isEmpty ? nil : Strings.Folders.mine; case 2: return Strings.Folders.recommended; default: return nil }
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section { case 0: return Strings.Folders.note; case 1: return folders.isEmpty ? nil : Strings.Folders.reorderNote; default: return nil }
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        if indexPath.section == 0 {
            content.text = Strings.Folders.create
            content.image = UIImage(systemName: "plus.circle.fill")
            content.imageProperties.tintColor = folders.count < Self.limit ? .pairxAccent : .pairxMuted
            content.textProperties.color = folders.count < Self.limit ? .pairxAccent : .pairxMuted
        } else if indexPath.section == 2 {
            let preset = presets[indexPath.row]
            content.text = preset.name
            content.secondaryText = preset.note
            content.secondaryTextProperties.color = .pairxMuted
            content.image = UIImage(systemName: "folder.badge.plus")
            content.imageProperties.tintColor = .pairxAccent
            var add = UIButton.Configuration.filled()
            add.title = Strings.Folders.add
            add.cornerStyle = .capsule
            add.buttonSize = .small
            add.baseBackgroundColor = .pairxAccentFill
            add.baseForegroundColor = .pairxOnAccentFill
            let button = UIButton(configuration: add, primaryAction: UIAction { [weak self] action in
                guard let self, self.adding.insert(preset.name).inserted else { return }
                (action.sender as? UIButton)?.isEnabled = false
                self.onAction("saveFolder", "", preset.json)
            })
            button.isEnabled = !adding.contains(preset.name)
            button.accessibilityLabel = "\(Strings.Folders.add): \(preset.name)"
            button.sizeToFit()
            cell.accessoryView = button
            cell.selectionStyle = .none
        } else {
            let folder = folders[indexPath.row]
            content.text = folder.name
            content.secondaryText = Self.describe(folder)
            content.secondaryTextProperties.color = .pairxMuted
            content.image = UIImage(systemName: "folder.fill")
            content.imageProperties.tintColor = .pairxAccent
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }
    /// «Группы, Сообщества · 3 чата»: the folder's types, then the chats added by hand.
    static func describe(_ folder: ChatViewState.Folder) -> String {
        let kinds = FolderKind.allCases.filter(folder.rules.kinds.contains).map(\.title)
        let chats = folder.conversation_ids.isEmpty && !kinds.isEmpty ? [] : [Strings.ChatList.chatsCount(folder.conversation_ids.count)]
        return ((kinds.isEmpty ? [] : [kinds.joined(separator: ", ")]) + chats).joined(separator: " · ")
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 0:
            guard folders.count < Self.limit else { return }
            openEditor(nil)
        case 1: openEditor(folders[indexPath.row])
        default: break
        }
    }
    func openEditor(_ folder: ChatViewState.Folder?, preselected: String? = nil) {
        // A second tap as the editor comes in.
        guard navigationController?.topViewController === self else { return }
        let editor = ChatFolderEditorController(folder: folder, conversations: conversations, preselected: preselected, onAction: onAction)
        navigationController?.pushViewController(editor, animated: true)
    }
    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { indexPath.section == 1 }
    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { indexPath.section == 1 }
    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
        proposed.section == 1 ? proposed : IndexPath(row: 0, section: 1)
    }
    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let folder = folders.remove(at: source.row)
        folders.insert(folder, at: destination.row)
        if let data = try? JSONSerialization.data(withJSONObject: folders.map(\.id)) {
            onAction("reorderFolders", "", String(decoding: data, as: UTF8.self))
        }
    }
    override func tableView(_ tableView: UITableView, commit style: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard style == .delete else { return }
        let folder = folders[indexPath.row]
        confirmDelete(folder, from: tableView.cellForRow(at: indexPath))
    }
    private func confirmDelete(_ folder: ChatViewState.Folder, from source: UIView?) {
        let alert = UIAlertController(title: Strings.ChatList.deleteFolderNamed(folder.name), message: Strings.ChatList.deleteFolderNote, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: Strings.ChatList.deleteFolder, style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.folders.removeAll { $0.id == folder.id }
            self.tableView.reloadData()
            self.onAction("deleteFolder", folder.id, "")
        })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = source ?? view
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }
}

/// What a folder holds: the chats added by hand and the chat types, and what is left out.
struct ChatFolderRules: Equatable {
    var name: String
    var included: [String]
    var kinds: Set<FolderKind>
    var excluded: [String]
    var excludeMuted: Bool
    var excludeRead: Bool
    var excludeArchived: Bool

    init(_ folder: ChatViewState.Folder?, preselected: String?) {
        name = folder?.name ?? ""
        included = folder?.conversation_ids ?? preselected.map { [$0] } ?? []
        kinds = folder?.rules.kinds ?? []
        excluded = folder?.rules.exclude_ids ?? []
        excludeMuted = folder?.exclude_muted ?? false
        excludeRead = folder?.exclude_read ?? false
        // A new folder leaves the archive out; one saved before folder types keeps what it had.
        excludeArchived = folder?.rules.exclude_archived ?? true
    }
    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    /// A name, and a chat or a type to show.
    var valid: Bool { !trimmedName.isEmpty && (!included.isEmpty || !kinds.isEmpty) }
    func json(id: String?) -> String {
        chatFolderJSON(id: id, name: trimmedName, ids: included, excludeMuted: excludeMuted, excludeRead: excludeRead,
                       rules: FolderRules(include_kinds: FolderKind.allCases.filter(kinds.contains).map(\.rawValue), exclude_archived: excludeArchived, exclude_ids: excluded))
    }
}

extension FolderKind {
    var title: String {
        switch self {
        case .friends: return Strings.Folders.kindFriends
        case .others: return Strings.Folders.kindOthers
        case .groups: return Strings.Folders.kindGroups
        case .communities: return Strings.Folders.kindCommunities
        }
    }
    var icon: UIImage? {
        switch self {
        case .friends: return FriendsGlyph.image(side: 24).withRenderingMode(.alwaysTemplate)
        case .others: return UIImage(systemName: "person.crop.circle.fill")
        case .groups: return UIImage(systemName: "person.3.fill")
        case .communities: return UIImage(systemName: "bubble.left.and.bubble.right.fill")
        }
    }
}

/// What a folder leaves out besides single chats.
enum FolderExclusion: CaseIterable {
    case muted, read, archived
    var title: String {
        switch self { case .muted: return Strings.Folders.muted; case .read: return Strings.Folders.read; case .archived: return Strings.Folders.archived }
    }
    var icon: UIImage? {
        UIImage(systemName: { switch self { case .muted: return "bell.slash.fill"; case .read: return "checkmark.message.fill"; case .archived: return "archivebox.fill" } }())
    }
    func on(_ rules: ChatFolderRules) -> Bool {
        switch self { case .muted: return rules.excludeMuted; case .read: return rules.excludeRead; case .archived: return rules.excludeArchived }
    }
    func set(_ value: Bool, in rules: inout ChatFolderRules) {
        switch self { case .muted: rules.excludeMuted = value; case .read: rules.excludeRead = value; case .archived: rules.excludeArchived = value }
    }
}

/// One folder: the name; «Включённые чаты» — «Добавить чаты», the chosen types and
/// chats; «Исключённые чаты» — «Исключить чаты», what is left out; and deleting it. A row of the lists goes with a swipe.
final class ChatFolderEditorController: UITableViewController, UITextFieldDelegate, UIAdaptivePresentationControllerDelegate {
    private let folder: ChatViewState.Folder?
    private var conversations: [PairxConversation]
    private let onAction: ChatFolderAction
    private var rules: ChatFolderRules
    /// What the editor opened with: leaving it with something else asks first.
    private let opened: ChatFolderRules
    private var saved = false
    /// The name the editor gave from a single type chosen, replaced while it was not typed over.
    private var givenName: String?
    static let maxChats = 100

    private enum Row {
        case name, addChats, kind(FolderKind), chat(String), excludeChats, exclusion(FolderExclusion), delete
    }
    private var sections: [[Row]] {
        var included: [Row] = [.addChats]
        included += FolderKind.allCases.filter(rules.kinds.contains).map { .kind($0) }
        // A chat the list no longer has (left, deleted) is not shown; the server drops it from the folder too.
        let known = Set(conversations.map(\.id))
        included += rules.included.filter(known.contains).map { .chat($0) }
        var excluded: [Row] = [.excludeChats]
        excluded += FolderExclusion.allCases.filter { $0.on(rules) }.map { .exclusion($0) }
        excluded += rules.excluded.filter(known.contains).map { .chat($0) }
        return [[.name], included, excluded] + (folder == nil ? [] : [[.delete]])
    }

    init(folder: ChatViewState.Folder?, conversations: [PairxConversation], preselected: String?, onAction: @escaping ChatFolderAction) {
        self.folder = folder; self.conversations = conversations; self.onAction = onAction
        rules = ChatFolderRules(folder, preselected: preselected)
        opened = rules
        super.init(style: .insetGrouped)
        title = folder == nil ? Strings.Folders.new : Strings.ChatList.editFolder
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: Strings.Common.cancel, primaryAction: UIAction { [weak self] _ in self?.leave() })
        } else {
            navigationItem.backAction = UIAction { [weak self] _ in self?.leave() }
        }
        tableView.tintColor = .pairxAccent
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: Strings.Common.done, primaryAction: UIAction { [weak self] _ in self?.save() })
        navigationItem.rightBarButtonItem?.style = .done
        navigationItem.rightBarButtonItem?.tintColor = .pairxAccentFill
        refreshDone()
    }
    func update(conversations: [PairxConversation]) {
        self.conversations = conversations
        tableView.reloadData()
    }
    private var changed: Bool { rules != opened }
    private func refreshDone() {
        navigationItem.rightBarButtonItem?.isEnabled = rules.valid
        // With changes, neither the sheet's swipe down nor the edge swipe back drops them unasked.
        isModalInPresentation = changed
        allowSwipeBack(!changed)
    }
    private func allowSwipeBack(_ allowed: Bool) {
        navigationController?.interactivePopGestureRecognizer?.isEnabled = allowed
        if #available(iOS 26.0, *) { navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = allowed }
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.presentationController?.delegate = self
        tableView.reloadData()
        refreshDone()
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        allowSwipeBack(true)
        if navigationController?.presentationController?.delegate === self { navigationController?.presentationController?.delegate = nil }
    }
    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) { confirmLeaving(closing: true) }

    private func close(sheet: Bool) {
        if sheet || navigationController?.viewControllers.first === self { dismiss(animated: true) }
        // «Назад» tapped twice takes only this page.
        else if navigationController?.topViewController === self { navigationController?.popViewController(animated: true) }
    }
    private func leave() {
        guard changed else { return close(sheet: false) }
        confirmLeaving(closing: false)
    }
    /// Save, drop or keep editing — `closing` when the sheet itself was swiped down, so the whole sheet goes.
    private func confirmLeaving(closing: Bool) {
        view.endEditing(true)
        // Without a name or anything to show there is nothing to save: the sheet says why instead of offering it.
        let alert = rules.valid ? UIAlertController(title: Strings.Folders.saveChanges, message: nil, preferredStyle: .actionSheet)
            : UIAlertController(title: Strings.Folders.leaveUnsaved, message: Strings.Folders.needsName, preferredStyle: .actionSheet)
        if rules.valid {
            alert.addAction(UIAlertAction(title: Strings.Common.save, style: .default) { [weak self] _ in self?.save(closing: closing) })
        }
        alert.addAction(UIAlertAction(title: Strings.Folders.discard, style: .destructive) { [weak self] _ in self?.close(sheet: closing) })
        alert.addAction(UIAlertAction(title: Strings.Folders.keepEditing, style: .cancel))
        // From the button that leaves: «Отмена», or the back button's place (it is not an item of this controller).
        if let cancel = navigationItem.leftBarButtonItem {
            alert.popoverPresentationController?.barButtonItem = cancel
        } else if let bar = navigationController?.navigationBar {
            alert.popoverPresentationController?.sourceView = bar
            alert.popoverPresentationController?.sourceRect = CGRect(x: bar.directionalLayoutMargins.leading, y: 0, width: 44, height: bar.bounds.height)
        }
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }
    private func save(closing: Bool = false) {
        let text = rules.json(id: folder?.id)
        // A second tap on «Готово» while the page goes made the folder twice.
        guard rules.valid, !text.isEmpty, !saved else { return }
        saved = true
        onAction("saveFolder", folder?.id ?? "", text)
        close(sheet: closing)
    }

    /// The picker of types and chats; its choice replaces the list.
    private func openPicker(including: Bool) {
        guard navigationController?.topViewController === self else { return }
        view.endEditing(true)
        let picker = ChatFolderPickerController(including: including, rules: rules, conversations: conversations) { [weak self] chosen in
            guard let self else { return }
            let single = chosen.kinds.count == 1 && chosen.included.isEmpty ? chosen.kinds.first : nil
            self.rules = chosen
            // One type and no single chats names an unnamed folder after it.
            if including, let single, self.rules.trimmedName.isEmpty || self.rules.name == self.givenName {
                self.rules.name = String(single.title.utf16.prefix(12)) ?? single.title
                self.givenName = self.rules.name
            }
            self.tableView.reloadData()
            self.refreshDone()
        }
        navigationController?.pushViewController(picker, animated: true)
    }
    private func conversation(_ id: String) -> PairxConversation? { conversations.first { $0.id == id } }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section { case 0: return Strings.Folders.name; case 1: return Strings.Folders.included; case 2: return Strings.Folders.excluded; default: return nil }
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section { case 1: return Strings.Folders.includedNote; case 2: return Strings.Folders.excludedNote; default: return nil }
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.imageProperties.tintColor = .pairxAccent
        content.imageProperties.maximumSize = CGSize(width: 28, height: 28)
        switch sections[indexPath.section][indexPath.row] {
        case .name:
            let field = UITextField()
            field.text = rules.name; field.placeholder = Strings.Folders.nameExample; field.delegate = self
            field.clearButtonMode = .whileEditing; field.returnKeyType = .done
            field.addAction(UIAction { [weak self, weak field] _ in
                guard let self, let field else { return }
                // The server keeps 12 UTF-16 units (ListCommand): the field stops there too, whole characters only, so a
                // name with emoji is saved as typed.
                var text = field.text ?? ""
                while text.utf16.count > 12 { text.removeLast() }
                if text != field.text { field.text = text }
                self.rules.name = field.text ?? ""; self.refreshDone()
            }, for: .editingChanged)
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                field.topAnchor.constraint(equalTo: cell.contentView.topAnchor), field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            cell.selectionStyle = .none
            return cell
        case .addChats, .excludeChats:
            let adding = indexPath.section == 1
            content.text = adding ? Strings.Folders.addChats : Strings.Folders.excludeChats
            content.image = UIImage(systemName: adding ? "plus.circle.fill" : "minus.circle.fill")
            content.textProperties.color = .pairxAccent
        case .kind(let kind):
            content.text = kind.title; content.image = kind.icon
            cell.selectionStyle = .none
        case .exclusion(let exclusion):
            content.text = exclusion.title; content.image = exclusion.icon
            cell.selectionStyle = .none
        case .chat(let id):
            // The chat's own avatar, as in the list (a group's photo or initials), not one icon for all.
            if let c = conversation(id) {
                let row = ChatFolderChatCell(c)
                row.selectionStyle = .none
                return row
            }
        case .delete:
            content.text = Strings.ChatList.deleteFolder; content.textProperties.color = .systemRed
            content.textProperties.alignment = .center
        }
        cell.contentConfiguration = content
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section][indexPath.row] {
        case .addChats: openPicker(including: true)
        case .excludeChats: openPicker(including: false)
        case .delete:
            guard let folder else { return }
            let alert = UIAlertController(title: Strings.ChatList.deleteFolderNamed(folder.name), message: Strings.ChatList.deleteFolderNote, preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: Strings.ChatList.deleteFolder, style: .destructive) { [weak self] _ in
                self?.onAction("deleteFolder", folder.id, "")
                self?.navigationController?.popViewController(animated: true)
            })
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
            alert.popoverPresentationController?.sourceView = tableView.cellForRow(at: indexPath) ?? view
            whenFree { [weak self] in self?.present(alert, animated: true) }
        default: break
        }
    }
    /// A type, a single chat or what is left out goes with a swipe.
    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let row = sections[indexPath.section][indexPath.row]
        let section = indexPath.section
        switch row {
        case .kind, .exclusion, .chat: break
        default: return nil
        }
        let remove = UIContextualAction(style: .destructive, title: Strings.Common.delete) { [weak self] _, _, done in
            guard let self else { return done(false) }
            switch row {
            case .kind(let kind): self.rules.kinds.remove(kind)
            case .exclusion(let exclusion): exclusion.set(false, in: &self.rules)
            case .chat(let id):
                if section == 1 { self.rules.included.removeAll { $0 == id } } else { self.rules.excluded.removeAll { $0 == id } }
            default: break
            }
            tableView.performBatchUpdates { tableView.deleteRows(at: [indexPath], with: .automatic) }
            self.refreshDone()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); return true }
}

/// «Добавить чаты» and «Исключить чаты»: the types on top (or what to leave out), then every chat, with a
/// search; «Готово» hands the choice back. A chat chosen here leaves the other list.
final class ChatFolderPickerController: UITableViewController, UISearchResultsUpdating {
    private let including: Bool
    private var rules: ChatFolderRules
    private let conversations: [PairxConversation]
    private let onDone: (ChatFolderRules) -> Void
    private var query = ""
    private var shown: [PairxConversation] {
        let all = conversations.filter { !$0.is_saved || including }
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return all }
        return all.filter { ($0.is_saved ? Strings.ChatList.notes : $0.name).localizedCaseInsensitiveContains(text) }
    }
    private var chosen: [String] { including ? rules.included : rules.excluded }

    init(including: Bool, rules: ChatFolderRules, conversations: [PairxConversation], onDone: @escaping (ChatFolderRules) -> Void) {
        self.including = including; self.rules = rules; self.conversations = conversations; self.onDone = onDone
        super.init(style: .insetGrouped)
        title = including ? Strings.Folders.includeTitle : Strings.Folders.excludeTitle
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.tintColor = .pairxAccent
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = Strings.Folders.search
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: Strings.Common.done, primaryAction: UIAction { [weak self] _ in
            guard let self, self.navigationController?.topViewController === self else { return }
            self.onDone(self.rules)
            self.navigationController?.popViewController(animated: true)
        })
        navigationItem.rightBarButtonItem?.style = .done
        navigationItem.rightBarButtonItem?.tintColor = .pairxAccentFill
    }
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != query else { return }
        query = text
        tableView.reloadData()
    }

    /// The types (or what to leave out) hide while searching for a chat.
    private var showsTypes: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? (showsTypes ? (including ? FolderKind.allCases.count : FolderExclusion.allCases.count) : 0) : shown.count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? (showsTypes ? Strings.Folders.chatTypes : nil) : Strings.Folders.chatsOf(chosen.count, ChatFolderEditorController.maxChats)
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 1 {
            let c = shown[indexPath.row]
            let row = ChatFolderChatCell(c)
            row.accessoryType = chosen.contains(c.id) ? .checkmark : .none
            return row
        }
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.imageProperties.tintColor = .pairxAccent
        content.imageProperties.maximumSize = CGSize(width: 28, height: 28)
        let on: Bool
        if including {
            let kind = FolderKind.allCases[indexPath.row]
            content.text = kind.title; content.image = kind.icon; on = rules.kinds.contains(kind)
        } else {
            let exclusion = FolderExclusion.allCases[indexPath.row]
            content.text = exclusion.title; content.image = exclusion.icon; on = exclusion.on(rules)
        }
        cell.contentConfiguration = content
        cell.accessoryType = on ? .checkmark : .none
        cell.accessibilityTraits = on ? [.button, .selected] : .button
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            if including {
                let kind = FolderKind.allCases[indexPath.row]
                if rules.kinds.contains(kind) { rules.kinds.remove(kind) } else { rules.kinds.insert(kind) }
            } else {
                let exclusion = FolderExclusion.allCases[indexPath.row]
                exclusion.set(!exclusion.on(rules), in: &rules)
            }
            tableView.reloadRows(at: [indexPath], with: .none)
            return
        }
        let id = shown[indexPath.row].id
        if including {
            if let index = rules.included.firstIndex(of: id) { rules.included.remove(at: index) }
            else if rules.included.count < ChatFolderEditorController.maxChats { rules.included.append(id); rules.excluded.removeAll { $0 == id } }
        } else {
            if let index = rules.excluded.firstIndex(of: id) { rules.excluded.remove(at: index) }
            else if rules.excluded.count < ChatFolderEditorController.maxChats { rules.excluded.append(id); rules.included.removeAll { $0 == id } }
        }
        tableView.reloadRows(at: [indexPath], with: .none)
        // The header's count follows the choice, in the system's own header style.
        UIView.performWithoutAnimation { tableView.reloadSections([1], with: .none) }
    }
}

/// A chat in the folder editor: its avatar and name, like a row of the chat list.
private final class ChatFolderChatCell: UITableViewCell {
    private let avatar = UIAvatarView()
    private let saved = UIImageView()
    private let name = UILabel()

    init(_ c: PairxConversation) {
        super.init(style: .default, reuseIdentifier: nil)
        avatar.avatarSize = 32
        avatar.isHidden = c.is_saved
        if !c.is_saved { avatar.configure(url: c.avatar_url, name: c.name, colorSeed: c.colorSeed) }
        saved.image = NotesGlyph.image(side: 32)
        saved.tintColor = UIAvatarView.systemTone.ink
        saved.backgroundColor = UIAvatarView.systemTone.fill
        saved.contentMode = .center
        saved.layer.cornerRadius = 16
        saved.clipsToBounds = true
        saved.isHidden = !c.is_saved
        name.text = c.is_saved ? Strings.ChatList.notes : c.name
        name.font = .preferredFont(forTextStyle: .body)
        name.adjustsFontForContentSizeCategory = true
        for v in [avatar, saved, name] { v.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(v) }
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: margins.leadingAnchor), avatar.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: 32), avatar.heightAnchor.constraint(equalToConstant: 32),
            saved.leadingAnchor.constraint(equalTo: margins.leadingAnchor), saved.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            saved.widthAnchor.constraint(equalToConstant: 32), saved.heightAnchor.constraint(equalToConstant: 32),
            name.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 14), name.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            name.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12), name.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
        ])
        isAccessibilityElement = true
        accessibilityLabel = name.text
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var accessoryType: UITableViewCell.AccessoryType {
        didSet { accessibilityTraits = accessoryType == .checkmark ? [.button, .selected] : .button }
    }
}
