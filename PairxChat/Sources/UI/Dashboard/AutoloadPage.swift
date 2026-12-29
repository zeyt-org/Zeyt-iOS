import SwiftUI

/// The rules of loading by itself (Core's MediaAutoload) for «Хранилище»: read anew when they change.
@MainActor final class AutoloadModel: ObservableObject {
    static let shared = AutoloadModel()
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: MediaAutoload.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
    }

    func form(_ network: MediaNetwork) -> MediaRuleForm { MediaAutoload.shared.form(network) }
    func binding(_ network: MediaNetwork) -> Binding<MediaRuleForm> {
        Binding { MediaAutoload.shared.form(network) } set: { [weak self] in
            self?.objectWillChange.send()
            MediaAutoload.shared.save($0, for: network)
        }
    }

    static func title(_ network: MediaNetwork) -> String { network == .mobile ? Strings.Autoload.mobile : Strings.Autoload.wifi }
    /// «20 МБ»: the limits are whole binary megabytes, and are said as such.
    nonisolated static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .memory).locale(AppLanguage.locale)).replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// The pages of the profile's stack.
    static func route(_ network: MediaNetwork) -> String { "storage/" + network.rawValue }
    static func network(_ route: String) -> MediaNetwork? {
        route.hasPrefix("storage/") ? MediaNetwork(rawValue: String(route.dropFirst("storage/".count))) : nil
    }
}

/// «Автозагрузка» on «Хранилище»: each network with what comes by itself on it in a few words.
struct AutoloadSection: View {
    @ObservedObject private var model = AutoloadModel.shared
    let open: (MediaNetwork) -> Void

    var body: some View {
        Section {
            row(.wifi)
            row(.mobile)
        } header: { Text(Strings.Autoload.title) }
    }

    private func row(_ network: MediaNetwork) -> some View {
        Button { open(network) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(AutoloadModel.title(network)).foregroundStyle(Color(uiColor: .pairxText))
                    Text(model.form(network).summary(AutoloadModel.size)).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxMuted)).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.accessibilityElement(children: .combine)
    }
}

/// What the phone loads by itself on one network, on the system's own grouped list, as «Хранилище».
struct AutoloadPage: View {
    @ObservedObject private var model = AutoloadModel.shared
    let network: MediaNetwork
    /// Room for the tab bar under a page of the profile.
    let bottom: CGFloat
    private var card: Color { Color(uiColor: .pairxSurface) }

    var body: some View {
        let form = model.binding(network)
        List {
            Section {
                Toggle(Strings.Autoload.automatic, isOn: form.automatic)
            }.listRowBackground(card)
            if form.wrappedValue.automatic {
                Section {
                    Toggle(Strings.Storage.photos, isOn: form.photos)
                    Toggle(Strings.Storage.videos, isOn: form.videos)
                    if form.wrappedValue.videos { sizes(Strings.Autoload.videoMax, form.videoMax) }
                    Toggle(Strings.Storage.files, isOn: form.files)
                    if form.wrappedValue.files { sizes(Strings.Autoload.fileMax, form.fileMax) }
                } footer: { Text(Strings.Autoload.note) }
                    .listRowBackground(card)
            }
            if form.wrappedValue.isChanged {
                Section {
                    Button { form.wrappedValue.reset() } label: { Text(Strings.Autoload.reset).multilineTextAlignment(.center).frame(maxWidth: .infinity) }
                }.listRowBackground(card)
            }
            Color.clear.frame(height: bottom).listRowBackground(Color.clear)
        }
        .animation(.default, value: form.wrappedValue)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .appBackground))
        .pairxTint()
    }

    private func sizes(_ title: String, _ size: Binding<Int64>) -> some View {
        Picker(title, selection: size) {
            ForEach(MediaRuleForm.sizes(with: size.wrappedValue), id: \.self) { Text(AutoloadModel.size($0)).tag($0) }
        }.pickerStyle(.menu)
    }
}
