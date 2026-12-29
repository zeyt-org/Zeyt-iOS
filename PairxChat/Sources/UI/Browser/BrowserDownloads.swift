import QuickLook
import SwiftUI
import UIKit
import WebKit

/// Coordinates `WKDownload` transfers into an account-scoped temporary folder cleaned up on sign-out.
@MainActor
final class BrowserDownloadCoordinator: NSObject, WKDownloadDelegate {
    private let directory: URL
    private var activeDownloads: [UUID: WKDownload] = [:]
    private var downloadIDs: [ObjectIdentifier: UUID] = [:]
    private var progressObservations: [UUID: NSKeyValueObservation] = [:]
    private var destinationURLs: [UUID: URL] = [:]
    private var lastProgressAt: [UUID: Date] = [:]

    var onBegin: ((String, URL?) -> UUID)?
    var onProgress: ((UUID, Int64, Int64?) -> Void)?
    var onFinish: ((UUID, URL) -> Void)?
    var onFail: ((UUID, String) -> Void)?

    init(account: String) {
        let safe = account.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-browser-downloads", isDirectory: true)
        self.directory = root.appendingPathComponent(String(safe), isDirectory: true)
        super.init()
        // The list of downloads lives as long as the app does: files of earlier launches are out of everyone's reach.
        let old = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-browser-old-\(UUID().uuidString)", isDirectory: true)
        if (try? FileManager.default.moveItem(at: root, to: old)) != nil {
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: old) }
        }
    }

    func attach(_ download: WKDownload) {
        download.delegate = self
    }

    func cancel(_ id: UUID) {
        guard let download = activeDownloads[id] else { return }
        let partial = forget(id)
        download.cancel { _ in
            if let partial { try? FileManager.default.removeItem(at: partial) }
        }
    }

    /// Drops what is kept about a transfer that is over; returns where its file is.
    @discardableResult
    private func forget(_ id: UUID) -> URL? {
        if let download = activeDownloads.removeValue(forKey: id) { downloadIDs.removeValue(forKey: ObjectIdentifier(download)) }
        progressObservations.removeValue(forKey: id)
        lastProgressAt.removeValue(forKey: id)
        return destinationURLs.removeValue(forKey: id)
    }

    func clearFiles() {
        for download in activeDownloads.values { download.cancel { _ in } }
        for id in Array(activeDownloads.keys) { forget(id) }
        try? FileManager.default.removeItem(at: directory)
    }

    func teardown() {
        clearFiles()
    }

    // MARK: - WKDownloadDelegate

    nonisolated func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String
    ) async -> URL? {
        await MainActor.run {
            let expected = response.expectedContentLength > 0 ? response.expectedContentLength : nil
            let destination = prepareDestination(for: suggestedFilename)
            let id = onBegin?(destination.lastPathComponent, response.url) ?? UUID()
            // An error page is not the file that was asked for.
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                onFail?(id, HTTPURLResponse.localizedString(forStatusCode: http.statusCode).capitalized(with: .current))
                return nil
            }
            if let expected, !hasRoom(for: expected) {
                onFail?(id, CocoaError(.fileWriteOutOfSpace).localizedDescription)
                return nil
            }

            activeDownloads[id] = download
            downloadIDs[ObjectIdentifier(download)] = id
            destinationURLs[id] = destination
            progressObservations[id] = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self] progress, _ in
                let completed = progress.completedUnitCount
                let total = progress.totalUnitCount > 0 ? progress.totalUnitCount : expected
                Task { @MainActor in self?.report(id, completed, total) }
            }
            return destination
        }
    }

    /// WebKit reports every chunk, hundreds a second on a fast network; the list is drawn five times a second.
    private func report(_ id: UUID, _ completed: Int64, _ total: Int64?) {
        guard activeDownloads[id] != nil else { return }
        let now = Date()
        if let last = lastProgressAt[id], now.timeIntervalSince(last) < 0.2 { return }
        lastProgressAt[id] = now
        onProgress?(id, completed, total)
    }

    nonisolated func downloadDidFinish(_ download: WKDownload) {
        Task { @MainActor in
            guard let id = downloadIDs[ObjectIdentifier(download)] else { return }
            if let localURL = forget(id) { onFinish?(id, localURL) }
        }
    }

    nonisolated func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        Task { @MainActor in
            guard let id = downloadIDs[ObjectIdentifier(download)] else { return }
            if let partial = forget(id) { try? FileManager.default.removeItem(at: partial) }
            onFail?(id, error.localizedDescription)
        }
    }

    /// A free name in the account's folder, also against transfers whose file is not there yet.
    private func prepareDestination(for suggested: String) -> URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let busy = Set(destinationURLs.values.map { $0.lastPathComponent.lowercased() })
        let name = BrowserDownloadName.unique(BrowserDownloadName.safe(suggested)) { name in
            busy.contains(name.lowercased()) || FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
        return directory.appendingPathComponent(name)
    }

    private func hasRoom(for bytes: Int64) -> Bool {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 else { return true }
        return bytes < free
    }
}

/// Native Quick Look preview for a downloaded file.
struct BrowserQuickLookSheet: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}

/// Native iOS Files export sheet (`UIDocumentPickerViewController`).
struct BrowserExportDocumentSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}

/// Sheet showing browser downloads and per-file actions (Preview, Send to chat, Save to Zeyt Files, Export).
struct BrowserDownloadsSheet: View {
    @ObservedObject var runtime: BrowserRuntime
    let close: () -> Void
    @State private var previewURL: URL?
    @State private var exportURL: URL?
    @State private var shareURL: URL?

    var body: some View {
        NavigationStack {
            Group {
                if runtime.downloads.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle")
                            .font(.largeTitle)
                            .foregroundStyle(Color(uiColor: .pairxMuted))
                            .accessibilityHidden(true)
                        Text(Strings.Browser.downloads)
                            .font(.headline)
                            .foregroundStyle(Color(uiColor: .pairxText))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(runtime.downloads) { item in
                            downloadRow(item)
                        }
                        .pairxRows()
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color(uiColor: .appBackground).ignoresSafeArea())
            .navigationTitle(Strings.Browser.downloads)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                    }
                    .tint(.primary)
                    .accessibilityLabel(Strings.Common.close)
                }
            }
        }
        .sheet(item: Binding(
            get: { previewURL.map { URLBox(url: $0) } },
            set: { if $0 == nil { previewURL = nil } }
        )) { box in
            BrowserQuickLookSheet(url: box.url)
        }
        .sheet(item: Binding(
            get: { exportURL.map { URLBox(url: $0) } },
            set: { if $0 == nil { exportURL = nil } }
        )) { box in
            BrowserExportDocumentSheet(url: box.url)
        }
        .sheet(item: Binding(
            get: { shareURL.map { URLBox(url: $0) } },
            set: { if $0 == nil { shareURL = nil } }
        )) { box in
            DownloadActivitySheet(url: box.url)
        }
    }

    @ViewBuilder
    private func downloadRow(_ item: BrowserDownloadItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(for: item))
                .font(.title3)
                .foregroundStyle(Color(uiColor: .pairxAccent))
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName)
                    .font(.body)
                    .foregroundStyle(Color(uiColor: .pairxText))
                    .lineLimit(1)
                statusSubtitle(item)
            }
            Spacer(minLength: 8)

            switch item.status {
            case .inProgress:
                Button {
                    runtime.cancelDownload(item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 30, height: 30)
                }
                .rowCircle()
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(Strings.Common.cancel)

            case .completed:
                if let localURL = item.localURL {
                    Menu {
                        Button {
                            previewURL = localURL
                        } label: {
                            Label(Strings.Browser.previewFile, systemImage: "eye")
                        }
                        Button {
                            close()
                            runtime.pendingShareFile = item
                        } label: {
                            Label(Strings.Browser.sendFileToChat, systemImage: "paperplane")
                        }
                        if runtime.canSaveToZeytFiles {
                            Button {
                                Task { await runtime.saveDownloadToZeytFiles(item) }
                            } label: {
                                Label(Strings.Browser.saveToFiles, systemImage: "folder")
                            }
                        }
                        Button {
                            exportURL = localURL
                        } label: {
                            Label(Strings.Browser.saveToDevice, systemImage: "square.and.arrow.down")
                        }
                        Button {
                            shareURL = localURL
                        } label: {
                            Label(Strings.Browser.shareSystem, systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(Color(uiColor: .pairxText))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Strings.Chat.more)
                }

            case .failed:
                EmptyView()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if case .completed = item.status, let localURL = item.localURL {
                previewURL = localURL
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                runtime.removeDownload(item.id)
            } label: {
                Label(Strings.Common.delete, systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func statusSubtitle(_ item: BrowserDownloadItem) -> some View {
        switch item.status {
        case .inProgress:
            if let progress = item.progress {
                ProgressView(value: progress)
                    .tint(Color(uiColor: .pairxAccentFill))
            } else {
                Text(ByteCountFormatter.string(fromByteCount: item.bytesWritten, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(Color(uiColor: .pairxMuted))
            }
        case .completed:
            let size = item.localURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int64 } ?? item.bytesWritten
            let text = size > 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : Strings.Browser.downloaded
            Text(text)
                .font(.caption)
                .foregroundStyle(Color(uiColor: .pairxMuted))
        case .failed(let message):
            Text(message.isEmpty ? Strings.Browser.downloadFailed : message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    private func iconName(for item: BrowserDownloadItem) -> String {
        switch item.status {
        case .inProgress: return "arrow.down.circle"
        case .completed: return "doc.fill"
        case .failed: return "exclamationmark.triangle"
        }
    }
}

/// Known by its address: made anew on every redraw, a random id would close and open the sheet again.
private struct URLBox: Identifiable {
    var id: URL { url }
    let url: URL
}

private struct DownloadActivitySheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
