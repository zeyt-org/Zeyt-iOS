import SwiftUI
import UIKit
import Charts

/// What the app keeps on the phone, by kind, measured off the main thread: the chat media of MediaCache (photos,
/// videos, files, voice messages, round videos) with what is beside it — the circles recorded here, the copies of videos
/// being watched, files half downloaded — and the caches of stickers, stories and apps.
@MainActor final class StorageModel: ObservableObject {
    static let shared = StorageModel()

    enum Kind: String, CaseIterable, Identifiable {
        case photos, videos, files, voice, circles, stickers, stories, apps
        var id: String { rawValue }
        var title: String {
            switch self {
            case .photos: return Strings.Storage.photos
            case .videos: return Strings.Storage.videos
            case .files: return Strings.Storage.files
            case .voice: return Strings.Storage.voice
            case .circles: return Strings.Storage.circles
            case .stickers: return Strings.Storage.stickers
            case .stories: return Strings.Storage.stories
            case .apps: return Strings.Storage.apps
            }
        }
        var icon: String {
            switch self {
            case .photos: return "photo"
            case .videos: return "film"
            case .files: return "doc"
            case .voice: return "waveform"
            case .circles: return "video.circle"
            case .stickers: return "face.smiling"
            case .stories: return "circle.dashed"
            case .apps: return "square.grid.2x2"
            }
        }
        /// The system's own colours, as iPhone Storage tells its categories apart; photos, the largest as a rule, take
        /// the app's accent. None is grey: a ring of one grey kind read as an empty or switched-off chart.
        var color: Color {
            switch self {
            case .photos: return Color(uiColor: .pairxAccent)
            case .videos: return .indigo
            case .files: return .teal
            case .voice: return .orange
            case .circles: return .purple
            case .stickers: return .yellow
            case .stories: return .green
            case .apps: return .pink
            }
        }
        var media: AttachmentFiles.Kind? { AttachmentFiles.Kind(rawValue: rawValue) }
    }

    @Published private(set) var sizes: [Kind: Int64] = [:]
    @Published private(set) var measuring = false
    @Published var limit: Int64 = MediaCache.shared.limit {
        didSet { if limit != oldValue { MediaCache.shared.limit = limit } }
    }
    @Published var keepDays: Int = MediaCache.shared.keepDays {
        didSet { if keepDays != oldValue { MediaCache.shared.keepDays = keepDays } }
    }
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: MediaCache.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var total: Int64 { sizes.values.reduce(0, +) }
    var measured: Bool { !sizes.isEmpty }

    /// «827 Б», «1,2 ГБ», the number and its unit kept on one line.
    /// In the app's language, not the phone's: «206 КБ» stood among English words.
    private static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file).locale(AppLanguage.locale)) }
    static func text(_ bytes: Int64) -> String { size(bytes).replacingOccurrences(of: " ", with: "\u{00A0}") }
    static func limitText(_ bytes: Int64) -> String { bytes <= 0 ? Strings.Storage.noLimit : size(bytes) }
    static func keepText(_ days: Int) -> String {
        switch days {
        case 3: return Strings.Storage.keep3d
        case 7: return Strings.Storage.keepWeek
        case 30: return Strings.Storage.keepMonth
        default: return Strings.Storage.keepForever
        }
    }
    /// The kinds that take room now, largest first.
    var kept: [Kind] { Kind.allCases.filter { (sizes[$0] ?? 0) > 0 }.sorted { (sizes[$0] ?? 0) > (sizes[$1] ?? 0) } }

    /// The caches outside MediaCache, for the signed-in account where they are per account.
    private static func folders(account: String) -> [Kind: URL] {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var folders: [Kind: URL] = [.stickers: caches.appendingPathComponent("pairx-stickers/files-v1", isDirectory: true)]
        if !account.isEmpty {
            folders[.stories] = caches.appendingPathComponent("pairx-stories/media-v1/\(JSEncoding.encodeURIComponent(account))", isDirectory: true)
        }
        if let apps = AppsRuntime.shared.cacheDirectory { folders[.apps] = apps }
        return folders
    }

    private nonisolated static func size(of folder: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    /// The chats' media by kind, with what lies beside the kept files. The smart reserve looks at the same numbers (ReserveKeeper).
    nonisolated static func media(_ files: AttachmentFiles, account: String) -> [AttachmentFiles.Kind: Int64] {
        var sizes = account.isEmpty ? [:] : files.usage(account: account)
        let beside = EncryptedMedia.temporarySizes()
        sizes[.circles, default: 0] += VideoCircleLibrary.size()
        sizes[.videos, default: 0] += beside.streams
        sizes[.files, default: 0] += beside.partials
        return sizes
    }

    /// The folder's files go, the folder stays: its cache writes into it without making it again.
    private nonisolated static func empty(_ folder: URL) {
        let manager = FileManager.default
        for item in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? manager.removeItem(at: item) }
    }

    /// Each measuring is numbered: only the latest one's sizes are shown (one that began before a clearing would show
    /// what was cleared).
    private var measurement = 0

    func refresh() {
        measurement += 1
        let current = measurement
        measuring = true
        let account = PairxChatMedia.account, folders = Self.folders(account: account), files = MediaCache.shared.files
        Task.detached(priority: .utility) {
            var sizes: [Kind: Int64] = [:]
            let media = Self.media(files, account: account)
            for kind in Kind.allCases {
                if let mediaKind = kind.media { sizes[kind] = media[mediaKind] ?? 0 }
                else { sizes[kind] = folders[kind].map(Self.size(of:)) ?? 0 }
            }
            await MainActor.run { [sizes] in
                guard self.measurement == current else { return }
                self.sizes = sizes
                self.measuring = false
            }
        }
    }

    /// Clears the given kinds, all of them by default.
    func clear(_ kinds: [Kind] = Kind.allCases) {
        let account = PairxChatMedia.account, folders = Self.folders(account: account), files = MediaCache.shared.files
        for kind in kinds { sizes[kind] = 0 }
        // What is downloading stops, and the file bubbles show their arrows again.
        AttachmentStore.shared.cleared()
        EncryptedMedia.shared.discardAll()
        if kinds.contains(.circles) { VideoCircleLibrary.shared.clear() }
        if kinds.contains(.photos) { Task { await ImageCache.shared.clear() } }
        let everything = Set(kinds) == Set(Kind.allCases)
        Task.detached(priority: .userInitiated) {
            // Everything: the account's whole folder, whatever an older build left in it.
            if everything, !account.isEmpty { files.erase(account: account) }
            for kind in kinds {
                if let media = kind.media { if !account.isEmpty { files.erase(account: account, kind: media) } }
                else if let folder = folders[kind] { Self.empty(folder) }
            }
            if kinds.contains(.videos) { EncryptedMedia.eraseStreams() }
            await MainActor.run { self.refresh() }
        }
    }
}

/// «Профиль → Хранилище» with what is kept now on its right.
struct StorageProfileRow: View {
    @ObservedObject private var model = StorageModel.shared
    let open: () -> Void
    var body: some View {
        ProfileRow(icon: "internaldrive", tint: Color(uiColor: .pairxAccent), title: Strings.Settings.storage,
                   value: model.measured ? StorageModel.text(model.total) : "", plain: true, action: open)
            .onAppear { model.refresh() }
    }
}

/// «Хранилище» on the system's own grouped list, as iPhone Storage and Telegram's storage usage:
/// a ring of what the app keeps by kind with the total in it and the kinds below, one «Очистить кэш…» that asks what
/// to clear, and the automatic rules — how long media stay and the most they may take — as system menus.
struct StoragePage: View {
    @ObservedObject private var model = StorageModel.shared
    /// Room for the tab bar under a page of the profile.
    let bottom: CGFloat
    /// «Автозагрузка» of a network, a page of its own.
    let openAutoload: (MediaNetwork) -> Void
    @State private var clearing = false
    private var muted: Color { Color(uiColor: .pairxMuted) }
    /// The cards stand on the app's own surface: the system's neutral grey cells looked foreign on the app's
    /// blue-grey background.
    private var card: Color { Color(uiColor: .pairxSurface) }

    var body: some View {
        List {
            Section {
                StorageChart(model: model).listRowSeparator(.hidden)
                ForEach(model.kept) { kind in
                    HStack(spacing: 12) {
                        Circle().fill(kind.color).frame(width: 10, height: 10).accessibilityHidden(true)
                        Text(kind.title)
                        Spacer()
                        Text(StorageModel.text(model.sizes[kind] ?? 0)).foregroundStyle(muted).monospacedDigit()
                    }.accessibilityElement(children: .combine)
                }
            }.listRowBackground(card)
            Section {
                Button { clearing = true } label: {
                    Text(Strings.Storage.clearCache).frame(maxWidth: .infinity)
                }.disabled(model.total == 0)
            }.listRowBackground(card)
            AutoloadSection(open: openAutoload).listRowBackground(card)
            Section {
                Picker(Strings.Storage.keep, selection: $model.keepDays) {
                    ForEach(MediaCache.keepChoices, id: \.self) { Text(StorageModel.keepText($0)).tag($0) }
                }.pickerStyle(.menu)
                Picker(Strings.Storage.maxSize, selection: $model.limit) {
                    ForEach(MediaCache.limits, id: \.self) { Text(StorageModel.limitText($0)).tag($0) }
                }.pickerStyle(.menu)
            } header: { Text(Strings.Storage.auto) } footer: { Text(Strings.Storage.autoNote) }
                .listRowBackground(card)
            // The enhanced transcription's model: the device's, apart from the account's media above.
            SpeechModelSection().listRowBackground(card)
            Color.clear.frame(height: bottom).listRowBackground(Color.clear)
        }
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .appBackground))
        .pairxTint()
        .onAppear { model.refresh() }
        .refreshable { model.refresh() }
        .sheet(isPresented: $clearing) {
            StorageClearSheet(model: model).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }
}

/// The ring of the kinds with the total in its middle (Swift Charts; a bar before iOS 17), or a quiet word while
/// nothing is kept.
private struct StorageChart: View {
    @ObservedObject var model: StorageModel
    var body: some View {
        VStack(spacing: 10) {
            if !model.measured {
                ProgressView().frame(maxWidth: .infinity, minHeight: 180)
            } else if model.total == 0 {
                // Nothing kept: the same ring, empty, with the nought in it, so the page keeps its shape and reads as
                // «clean», not as something missing.
                ZStack {
                    Circle().strokeBorder(Color(uiColor: .pairxText).opacity(0.08), lineWidth: 36)
                    VStack(spacing: 2) {
                        Text(StorageModel.text(0)).font(.title2.bold()).monospacedDigit()
                        Text(Strings.Storage.onIphone).font(.caption).foregroundStyle(Color(uiColor: .pairxMuted))
                    }
                }.frame(width: 200, height: 200).frame(maxWidth: .infinity)
                Text(Strings.Storage.empty).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.center)
            } else if #available(iOS 17.0, *) {
                Chart(model.kept) { kind in
                    SectorMark(angle: .value(kind.title, Double(model.sizes[kind] ?? 0)), innerRadius: .ratio(0.64), angularInset: 1.5)
                        .cornerRadius(4).foregroundStyle(kind.color)
                }
                .chartLegend(.hidden)
                .frame(height: 200)
                .chartBackground { _ in
                    VStack(spacing: 2) {
                        Text(StorageModel.text(model.total)).font(.title2.bold()).monospacedDigit()
                        Text(Strings.Storage.onIphone).font(.caption).foregroundStyle(Color(uiColor: .pairxMuted))
                    }
                }
                .accessibilityLabel(Strings.Storage.used(StorageModel.text(model.total)))
            } else {
                Text(Strings.Storage.used(StorageModel.text(model.total))).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                Chart(model.kept) { kind in
                    BarMark(x: .value(kind.title, Double(model.sizes[kind] ?? 0))).foregroundStyle(kind.color)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
                .frame(height: 14).clipShape(Capsule())
            }
        }.padding(.vertical, 8).animation(.easeInOut(duration: 0.25), value: model.total)
    }
}

/// «Очистить кэш»: the kinds that take room, each chosen or not (all at first), and one button with what it frees.
private struct StorageClearSheet: View {
    @ObservedObject var model: StorageModel
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<StorageModel.Kind> = Set(StorageModel.Kind.allCases)
    private var picked: [StorageModel.Kind] { model.kept.filter { chosen.contains($0) } }
    private var freed: Int64 { picked.reduce(0) { $0 + (model.sizes[$1] ?? 0) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.kept) { kind in
                        Button {
                            if chosen.contains(kind) { chosen.remove(kind) } else { chosen.insert(kind) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: chosen.contains(kind) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).foregroundStyle(chosen.contains(kind) ? kind.color : Color(uiColor: .pairxMuted))
                                Text(kind.title).foregroundStyle(Color(uiColor: .pairxText))
                                Spacer()
                                Text(StorageModel.text(model.sizes[kind] ?? 0)).foregroundStyle(Color(uiColor: .pairxMuted)).monospacedDigit()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(chosen.contains(kind) ? .isSelected : [])
                    }
                } footer: { Text(Strings.Storage.clearNote) }
            }
            .navigationTitle(Strings.Storage.clearSheetTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button(role: .destructive) {
                    model.clear(picked)
                    dismiss()
                } label: {
                    Text(Strings.Storage.clearSelected(StorageModel.text(freed))).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large).buttonBorderShape(.capsule)
                .disabled(picked.isEmpty)
                .padding(.horizontal, 20).padding(.bottom, 8)
            }
        }
    }
}
