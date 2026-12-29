import SwiftUI
import UIKit

/// A card of «Файлы» in a chat, tapped: an invitation is taken by opening it; a folder opens as its page
/// of «Файлы» over the chat, a file in the system's preview (downloaded first if only in the cloud).
@MainActor enum FilesChatOpen {
    static func open(_ link: FilesShareLink, preview: Bool) async {
        let model = FilesPresentation.shared(preview: preview)
        guard let place = await model.shares.openCard(link, files: model.store) else { return }
        if model.store.entry(place) == nil { model.store.refresh() }
        for _ in 0..<40 where model.store.entry(place) == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        let entry = model.store.entry(place)
        if entry?.isFolder ?? link.isRoot {
            present(AnyView(FilesChatFolder(model: model, folder: place)))
        } else if let entry, let url = await model.store.open(entry) {
            FilesPreview.show([url], start: 0)
        }
    }

    private static func present(_ view: AnyView) {
        let host = UIHostingController(rootView: view)
        host.modalPresentationStyle = .pageSheet
        ScreenFront.present(host)
    }
}

/// A shared folder opened from a chat's card: the folder's page of «Файлы» on its own stack, with «Готово».
private struct FilesChatFolder: View {
    @ObservedObject var model: FilesPresentation
    let folder: String
    @State private var path: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            FilesPage(model: model, route: "files:folder:" + folder, push: { path.push($0) }, bottom: 0)
                .navigationTitle(FilesPage.title("files:folder:" + folder)).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
                .navigationDestination(for: String.self) { route in
                    FilesPage(model: model, route: route, push: { path.push($0) }, bottom: 0)
                        .navigationTitle(FilesPage.title(route)).navigationBarTitleDisplayMode(.inline)
                }
        }
        .tint(Color(uiColor: .pairxText))
    }
}
