import SwiftUI

/// Device management inside the account sheet. The store survives navigation, so a late response
/// cannot resurrect a dismissed row or overwrite a newer revocation.
struct AppSessionsView: View {
    @ObservedObject var model: AccountPresentation
    let close: () -> Void
    @State private var confirmOthers = false
    private var store: SessionsStore { model.sessions }
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        NavigationStack {
            Form {
                if store.sessions != nil {
                    if let current = store.current {
                        Section(Strings.Sessions.thisDevice) { NavigationLink { SessionDetailsView(model: model, session: current) } label: { SessionRow(session: current, keys: keysShown) } }
                    }
                    if store.others.isEmpty {
                        Section {
                            VStack(spacing: 8) {
                                PairxAnimationImage(animation: .devices).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                                Text(Strings.Sessions.noOthers).font(.headline)
                                Text(Strings.Sessions.noOthersNote).font(.subheadline).foregroundStyle(muted)
                            }
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 8)
                        }
                        .listRowBackground(Color.clear)
                    } else {
                        Section {
                            ForEach(store.others) { session in
                                NavigationLink { SessionDetailsView(model: model, session: session) } label: { SessionRow(session: session, keys: keysShown) }
                            }
                        } header: { Text(Strings.Sessions.active) } footer: { Text(Strings.Sessions.activeNote) }
                        Section {
                            Button(role: .destructive) { confirmOthers = true } label: {
                                HStack {
                                    Text(Strings.Sessions.endOthers)
                                    if store.pending == .others { Spacer(); ProgressView() }
                                }
                            }
                            .disabled(store.busy)
                        } footer: { Text(Strings.Sessions.endOthersNote) }
                    }
                } else if store.loading {
                    Section { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24) }
                } else {
                    Section {
                        VStack(spacing: 12) {
                            PairxAnimationImage(animation: .error).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                            Text(store.error ?? Strings.Sessions.loadFailed).multilineTextAlignment(.center)
                            Button(Strings.Common.retry) { store.load() }.disabled(store.busy)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                    }
                }
                if let message = store.notice ?? sessionsMessage {
                    Section { Text(message).font(.footnote).foregroundStyle(muted).accessibilityAddTraits(.updatesFrequently) }
                }
            }
            .refreshable { await store.reload() }
            .navigationTitle(Strings.Account.devices).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { close() }.disabled(store.busy) }
            }
            .onAppear { store.setActive(true) }
            .onDisappear { store.setActive(false) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in store.load() }
            .alert(Strings.Sessions.endOthersQuestion, isPresented: $confirmOthers) {
                Button(Strings.Common.cancel, role: .cancel) {}
                Button(Strings.Sessions.end, role: .destructive) { Task { _ = await store.endOtherSessions() } }
            } message: { Text(store.others.count == 1 ? Strings.Sessions.endOneNote : Strings.Sessions.endManyNote(store.others.count)) }
        }
    }
    private var sessionsMessage: String? { store.sessions == nil ? nil : store.error }
    /// Marks of end-to-end encryption only once the server does it.
    private var keysShown: Bool { if let phase = model.keys?.phase, phase != .off { return true }; return false }
}

private struct SessionRow: View {
    let session: AccountSession
    var keys = false
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var icon: String {
        switch session.platform {
        case "android": return "candybarphone"
        case "web": return "globe"
        case "cli": return "terminal"
        default: return "iphone"
        }
    }
    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: icon).font(.title3).frame(width: 30, height: 30).foregroundStyle(Color(uiColor: .pairxAccent))
                if session.current {
                    Circle().fill(.green).frame(width: 9, height: 9).overlay(Circle().stroke(Color(uiColor: .pairxSurface), lineWidth: 2))
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title).font(.body)
                let activity = session.current ? Strings.Sessions.onlineNow : session.lastUsed.formatted(.relative(presentation: .named).locale(AppLanguage.locale))
                Text([session.locationTitle, activity].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(session.current ? .green : muted)
                if !session.versionLine.isEmpty { Text(session.versionLine).font(.footnote).foregroundStyle(muted) }
                if keys && session.keyDevice != nil {
                    // Not a Label: in a list it keeps its icon a column of its own, and the line under the row moves with it.
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.shield.fill").accessibilityHidden(true)
                        Text(Strings.Keys.confirmed)
                    }
                    .font(.footnote).foregroundStyle(Color(uiColor: .pairxAccent))
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(session.current ? Strings.Sessions.thisDeviceLabel(session.title) : session.title)
    }
}

private struct SessionDetailsView: View {
    @ObservedObject var model: AccountPresentation
    let session: AccountSession
    @Environment(\.dismiss) private var dismiss
    @State private var confirmEnd = false
    private var store: SessionsStore { model.sessions }
    private var ending: Bool { store.pending == .session(session.id) }

    var body: some View {
        Form {
            Section {
                LabeledContent(Strings.Sessions.device, value: session.title)
                if let app = session.appVersion { LabeledContent(Strings.ChatList.app, value: "\(Brand.app) \(app)") }
                if let os = session.osVersion { LabeledContent(Strings.Sessions.system, value: os) }
                LabeledContent(Strings.Settings.signInMethod, value: session.methodTitle)
            }
            Section {
                LabeledContent(Strings.Sessions.firstSignIn, value: session.createdAt.formatted(Date.FormatStyle(date: .long, time: .shortened).locale(AppLanguage.locale)))
                LabeledContent(Strings.Sessions.lastActivity, value: session.current ? Strings.Sessions.now : session.lastUsed.formatted(Date.FormatStyle(date: .long, time: .shortened).locale(AppLanguage.locale)))
                if let location = session.locationTitle { LabeledContent(Strings.Sessions.location, value: location) }
                if let observed = session.locationObservedAt {
                    LabeledContent(Strings.Sessions.locationFound, value: observed.formatted(Date.FormatStyle(date: .long, time: .shortened).locale(AppLanguage.locale)))
                }
            } header: { Text(Strings.Sessions.activity) } footer: { Text(Strings.Sessions.locationNote) }
            if !session.current {
                Section {
                    Button(role: .destructive) { confirmEnd = true } label: {
                        HStack {
                            Text(Strings.Sessions.endSession)
                            if ending { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(store.busy)
                } footer: { Text(Strings.Sessions.endSessionNote) }
                // Only a confirmed device has the encryption key: for another, ending its session is all there is.
                if session.keyDevice != nil, let keys = model.keys, keys.phase == .confirmed, keys.replaces, keys.replacement?.switched != true {
                    Section {
                        Button(Strings.Keys.stolen, role: .destructive) { model.open(.stolen, stolen: session) }.disabled(store.busy || keys.busy)
                    } footer: { Text(Strings.Keys.stolenNote) }
                }
            }
            if let notice = store.notice ?? model.keys?.notice { Section { Text(notice).font(.footnote).accessibilityAddTraits(.updatesFrequently) } }
        }
        .navigationTitle(session.title).navigationBarTitleDisplayMode(.inline)
        .holdsSheet(store.busy)
        .alert(Strings.Sessions.endNamed(session.title), isPresented: $confirmEnd) {
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Sessions.end, role: .destructive) {
                Task {
                    // A confirmed device ends with a revocation signed by the account key, which ends its session too: every
                    // app can check it, and the service cannot keep the device or revoke one on its own.
                    if let device = session.keyDevice, let keys = model.keys, keys.phase == .confirmed {
                        if await keys.revoke(device: device) { store.load(); dismiss() }
                    } else if await store.endSession(session.id) == .done { dismiss() }
                }
            }
        } message: { Text(Strings.Sessions.endNote) }
    }
}
