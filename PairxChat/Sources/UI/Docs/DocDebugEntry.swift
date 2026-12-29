#if DEBUG
import FileProvider
import SwiftUI

/// Debug only, until «Файлы» open documents themselves (drive-ios): an account's real document over the extension, for
/// checking on the stand (the design notes here). Not in Release.
///
/// - `-docCreate`: a new document at the top of the person's «Файлы» (`createDocNode`, then `DocNetDocument.create`),
///   opened as its creator; its ids go to the log as `docs debug: -docOpen=<volume>:<doc_id>`.
/// - `-docOpen=<volume>:<doc_id>`: that document, as a shortcut in «Файлы» would open it.
///
/// Both wait for the signed-in account's documents (DocAccount, «Файлы» on) before opening.
enum DocDebugEntry {
    enum Ask: Equatable { case create, open(volume: String, docId: String) }

    static var ask: Ask? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-docCreate") { return .create }
        guard let value = arguments.first(where: { $0.hasPrefix("-docOpen=") })?.dropFirst(9) else { return nil }
        let parts = value.split(separator: ":").map(String.init)
        guard parts.count == 2 else { return nil }
        return .open(volume: parts[0], docId: parts[1])
    }

    /// The one creation of a launch: the cover can be shown again (after the username screen, say), with state of its
    /// own, and would make a second document.
    @MainActor static var creating: Task<Result<(volume: Data, node: Data, docId: Data), Error>, Never>?

    static func hex(_ id: Data) -> String { UUID(uuid: id.withUnsafeBytes { $0.load(as: uuid_t.self) }).uuidString.lowercased() }
}

/// The way in for `-docCreate` and `-docOpen=`, with a way out.
struct DocDebugCover: View {
    let ask: DocDebugEntry.Ask
    @Environment(\.dismiss) private var dismiss
    @State private var request: DocOpenRequest?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if let request {
                    DocEditorScreen(request: request)
                } else if let failure {
                    Text(verbatim: failure).font(.footnote.monospaced()).padding()
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .appBackground))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.backward") }.accessibilityLabel(Strings.Common.back)
                }
            }
        }
        .task { await start() }
    }

    private func start() async {
        // The account's documents come with its shell (AppShell → DocAccount.signedIn).
        for _ in 0..<240 where DocEditorStore.localStore?() == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
        guard DocEditorStore.localStore?() != nil else { failure = "docs debug: no account's documents (signed in? Files on?)"; return }
        switch ask {
        case .open(let volume, let docId):
            request = DocOpenRequest(volume: volume, node: "", docId: docId, name: "", role: .edit, preview: false)
        case .create:
            let name = Strings.Docs.newDocument  // as «＋ → Документ» names it: the first line renames it
            let creating = DocDebugEntry.creating ?? Task.detached { () -> Result<(volume: Data, node: Data, docId: Data), Error> in
                Result {
                    let drive = DocDriveFiles()
                    let node = try drive.createDocNode(parent: NSFileProviderItemIdentifier.rootContainer.rawValue, name: name, kind: .doc)
                    let docId = try DocNetDocument.create(drive: drive, volume: node.volume, node: node.node)
                    return (node.volume, node.node, docId)
                }
            }
            DocDebugEntry.creating = creating
            let made = await creating.value
            switch made {
            case .success(let made):
                let volume = DocDebugEntry.hex(made.volume), docId = DocDebugEntry.hex(made.docId)
                NSLog("docs debug: -docOpen=%@:%@", volume, docId)
                request = DocOpenRequest(volume: volume, node: DocDebugEntry.hex(made.node), docId: docId, name: name,
                                         role: .edit, preview: false, created: true)
            case .failure(let error):
                failure = "docs debug: creating: \(error)"
            }
        }
    }
}
#endif
