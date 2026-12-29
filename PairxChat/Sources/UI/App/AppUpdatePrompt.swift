import SwiftUI
import UIKit

/// «Вышло обновление»: when the App Store has a later version than this one, a sheet says so once
/// for that version, with «Обновить» to the store and «Не сейчас». The version comes from Apple's public lookup
/// (AppStoreUpdate.swift), asked at most every six hours; it holds no account or device data.
@MainActor final class AppUpdatePromptModel: ObservableObject {
    @Published private(set) var release: AppStoreUpdate.Release?
    /// The tabs are on screen: a sheet asked for while the shell is still sliding in is never shown by iOS.
    @Published private(set) var ready = false
    var shown: Bool { ready && release != nil && !required }
    /// The service no longer gives this version its chats (RequiredUpdate.swift): a screen that cannot be closed.
    @Published private(set) var required = false
    /// The day this version stops working, while the sheet warns of it.
    @Published private(set) var deadline: Date?
    /// The app's page in the App Store.
    private static let trackID = 6816601120

    func requireUpdate() { if !required { required = true; release = nil; deadline = nil } }
    /// A week before the day: the sheet «Вышло обновление» with the day in it, once a day.
    func warn(_ warning: RequiredUpdate.Warning) {
        guard !required, deadline == nil, RequiredUpdate.shouldWarn() else { return }
        deadline = warning.by
        release = AppStoreUpdate.Release(version: warning.version, trackID: Self.trackID)
    }
    func openStore() {
        if let url = URL(string: "itms-apps://apps.apple.com/app/id\(release?.trackID ?? Self.trackID)") { UIApplication.shared.open(url) }
    }
    private var checking = false
    private static let bundleID = "org.example.zeyt"
    private var installed: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    /// Called when the tabs appear; the sheet may follow once the shell has settled.
    func appeared() {
        guard !ready else { return }
        Task { [weak self] in try? await Task.sleep(nanoseconds: 900_000_000); self?.ready = true }
    }

    /// Asks the App Store when a check is due: at launch and on coming back to the app.
    func check() {
        #if DEBUG
        // `-ZeytUpdateDemo 1.0.9` shows the sheet as if that version were in the store (the demonstration's check).
        // `-ZeytUpdateRequired 1` shows the mandatory screen, `-ZeytUpdateWarning 1.0.9` the week's warning.
        if UserDefaults.standard.bool(forKey: "ZeytUpdateRequired") { requireUpdate(); return }
        if let version = UserDefaults.standard.string(forKey: "ZeytUpdateWarning"), !version.isEmpty {
            if release == nil { deadline = Date().addingTimeInterval(5 * 86_400); release = AppStoreUpdate.Release(version: version, trackID: Self.trackID) }
            return
        }
        if let version = UserDefaults.standard.string(forKey: "ZeytUpdateDemo"), !version.isEmpty {
            let demo = AppStoreUpdate.Release(version: version, trackID: 6816601120)
            if release == nil, AppStoreUpdate.shouldShow(installed: installed, store: demo, told: AppStoreUpdate.told()) { release = demo }
            return
        }
        #endif
        guard !checking, release == nil, AppStoreUpdate.isDue() else { return }
        checking = true
        let installed = installed
        // The device's region, which is almost always its App Store country; a store without the app asks Apple's default.
        let country = Locale.current.region?.identifier
        Task { [weak self] in
            let found = await Self.lookup(country: country)
            guard let self else { return }
            self.checking = false
            guard let found else { return }
            AppStoreUpdate.markChecked()
            if AppStoreUpdate.shouldShow(installed: installed, store: found, told: AppStoreUpdate.told()) { self.release = found }
        }
    }
    private static func lookup(country: String?) async -> AppStoreUpdate.Release? {
        for region in [country, nil] {
            guard let url = AppStoreUpdate.lookupURL(bundleID: bundleID, country: region) else { continue }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.httpMethod = "GET"
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            if let release = AppStoreUpdate.release(from: data) { return release }
            if region == nil { return nil }
        }
        return nil
    }

    /// The sheet is on screen: this version is never told again, however it is closed.
    func presented() {
        if deadline != nil { RequiredUpdate.markWarned(); return }
        if let release { AppStoreUpdate.markTold(release.version) }
    }
    func update() {
        guard release != nil else { return }
        openStore()
        close()
    }
    func close() {
        if deadline != nil { RequiredUpdate.markWarned() } else if let release { AppStoreUpdate.markTold(release.version) }
        release = nil; deadline = nil
    }
}

/// The sheet: the logo, what the update brings in general words, «Обновить» and «Не сейчас».
struct AppUpdatePromptView: View {
    @ObservedObject var model: AppUpdatePromptModel
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 26
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    AppMark(size: 88).padding(.top, 36).padding(.bottom, 8)
                    Text(Strings.Update.title).font(.system(size: titleSize, weight: .bold)).multilineTextAlignment(.center)
                    Text(model.deadline.map { Strings.Update.warningText($0.formatted(.dateTime.day().month(.wide))) } ?? Strings.Update.text)
                        .font(.body).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.center)
                    if let version = model.release?.version {
                        Text(Strings.Update.version(version)).font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted)).padding(.top, 2)
                    }
                }.padding(.horizontal, 28).frame(maxWidth: .infinity)
            }
            VStack(spacing: 14) {
                AuthPrimaryButton(title: Strings.Update.action) { model.update() }
                AuthSecondaryButton(title: Strings.Update.later) { model.close() }
            }.padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 20)
        }
        .presentationDetents([.height(500), .large])
        .presentationDragIndicator(.visible)
        .onAppear { model.presented() }
    }
}

/// «Обновите Zeyt»: this version no longer gets its chats. The whole screen, with
/// one way on — the App Store; it cannot be closed. The account stays signed in: after the update everything is here.
struct RequiredUpdateView: View {
    @ObservedObject var model: AppUpdatePromptModel
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 28
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            VStack(spacing: 16) {
                AppMark(size: 104).padding(.bottom, 12)
                Text(Strings.Update.requiredTitle).font(.system(size: titleSize, weight: .bold)).multilineTextAlignment(.center)
                Text(Strings.Update.requiredText).font(.body).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.center)
            }.padding(.horizontal, 32).frame(maxWidth: 520)
            Spacer(minLength: 24)
            AuthPrimaryButton(title: Strings.Update.action) { model.openStore() }
                .padding(.horizontal, 24).padding(.bottom, 28).frame(maxWidth: 520)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
        .interactiveDismissDisabled()
    }
}
