import SwiftUI

/// «Для разработчиков» in «Профиль → Приложения»: «Вход в CLI» and the
/// computers where `pairx` is signed in, each of which can be ended. Drawn with the profile's groups.
struct CliDeveloperGroup: View {
    let logins: CliLogins
    @State private var sessions: [CliSession] = []
    @State private var signingIn = false
    @State private var ending: CliSession?
    @State private var problem: String?
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        ProfileGroup(Strings.Cli.forDevelopers, footer: problem ?? Strings.Cli.note) {
            ProfileRow(icon: "terminal", tint: Color(uiColor: .pairxAccent), title: Strings.Cli.signIn, plain: true) { signingIn = true }
            ForEach(sessions) { session in
                ProfileDivider()
                ProfileCell {
                    Image(systemName: "laptopcomputer").frame(width: 30).foregroundStyle(Color(uiColor: .pairxAccent)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.title).lineLimit(1).foregroundStyle(Color(uiColor: .pairxText))
                        Text(["pairx " + (session.version ?? ""), session.lastUsed.formatted(.relative(presentation: .named))]
                            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " · "))
                            .font(.caption).lineLimit(1).foregroundStyle(muted)
                    }
                    Spacer(minLength: 8)
                    Button(Strings.Cli.end, role: .destructive) { ending = session }.buttonStyle(.borderless).foregroundStyle(.red)
                }
            }
        }
        .task { await load() }
        .sheet(isPresented: $signingIn, onDismiss: { Task { await load() } }) { CliLoginSheet(logins: logins).pairxTint() }
        .confirmationDialog(Strings.Cli.endQuestion(ending?.title ?? ""), isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), titleVisibility: .visible) {
            Button(Strings.Cli.end, role: .destructive) { if let session = ending { end(session) } }
        } message: { Text(Strings.Cli.endNote) }
    }

    private func load() async {
        do { sessions = try await logins.sessions(); problem = nil } catch { problem = (error as? ApiError)?.message ?? Strings.Cli.loadFailed }
    }

    private func end(_ session: CliSession) {
        Task {
            do { sessions = try await logins.end(session.id); problem = nil } catch { problem = (error as? ApiError)?.message ?? Strings.Cli.endFailed }
        }
    }
}

/// Signing the CLI in, in steps like the sign-in screens: the code from the terminal, who asks and what it may do,
/// done. Nothing is allowed without «Разрешить».
struct CliLoginSheet: View {
    let logins: CliLogins
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var asking: CliRequest?
    @State private var allowed: Bool?
    @State private var busy = false
    @State private var notice = ""
    @FocusState private var focus: AuthFocus?
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        Group {
            if let allowed { doneStep(allowed) } else if let asking { confirmStep(asking) } else { codeStep }
        }.interactiveDismissDisabled(busy)
    }

    private var codeStep: some View {
        AuthStep(title: Strings.Cli.signIn, subtitle: Strings.Cli.enterCode, back: { dismiss() }, closes: true, busy: busy) {
            CliCodeField(code: $code, focus: $focus) { lookup() }
            AuthNotice(text: notice)
            Text(logins.demonstration ? Strings.Cli.demoNote
                                      : Strings.Cli.dontShare)
                .font(.footnote).foregroundStyle(muted).padding(.top, 4).padding(.horizontal, 4)
        } actions: {
            AuthPrimaryButton(title: Strings.Common.next, busy: busy, enabled: CliCode.normalize(code) != nil) { lookup() }
        }
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = .code }
        .onChange(of: code) { value in
            notice = ""
            if CliCode.normalize(value) != nil { lookup() }
        }
    }

    private func confirmStep(_ request: CliRequest) -> some View {
        AuthStep(title: Strings.Cli.allowQuestion, subtitle: Strings.Cli.allowNote, back: { asking = nil; notice = "" }, busy: busy) {
            VStack(alignment: .leading, spacing: 10) {
                Label(request.computer ?? Strings.Cli.computer, systemImage: "laptopcomputer").font(.headline)
                let system = [request.system, request.version.map { "pairx \($0)" }].compactMap { $0 }.joined(separator: " · ")
                if !system.isEmpty { Text(system).foregroundStyle(muted) }
                if let network = request.network { Text(Strings.Cli.network(network)).foregroundStyle(muted) }
                Text(Strings.Cli.requested(request.requested.formatted(.relative(presentation: .named)))).foregroundStyle(muted)
            }.font(.subheadline).padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            ability(Strings.Cli.can, [("arrow.up.doc", Strings.Cli.canUpload), ("arrow.uturn.backward", Strings.Cli.canRelease)], tint: .green)
            ability(Strings.Cli.cannot, [("bubble.left.and.bubble.right", Strings.Cli.cannotRead), ("square.grid.2x2", Strings.Cli.cannotData),
                                  ("person.badge.key", Strings.Cli.cannotAccount)], tint: .red)
            Text(Strings.Cli.declineHint).font(.footnote).foregroundStyle(muted).padding(.top, 4)
            AuthNotice(text: notice)
        } actions: {
            AuthPrimaryButton(title: Strings.Cli.allow, busy: busy) { decide(true) }
            AuthSecondaryButton(title: Strings.Cli.decline, destructive: true) { decide(false) }.disabled(busy)
        }
    }

    private func ability(_ title: String, _ items: [(String, String)], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.footnote.weight(.semibold)).foregroundStyle(muted)
            ForEach(items, id: \.1) { icon, text in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: icon).foregroundStyle(tint).frame(width: 26).accessibilityHidden(true)
                    Text(text).foregroundStyle(Color(uiColor: .pairxText)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(.top, 10)
    }

    private func doneStep(_ allowed: Bool) -> some View {
        AuthStep(title: allowed ? Strings.Common.done : Strings.Cli.declined,
                 subtitle: allowed ? Strings.Cli.allowedNote
                                   : Strings.Cli.declinedNote) {
            Image(systemName: allowed ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 64))
                .foregroundStyle(allowed ? Color.green : muted).frame(maxWidth: .infinity).padding(.top, 24).accessibilityHidden(true)
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done) { dismiss() }
        }
    }

    private func lookup() {
        guard !busy, CliCode.normalize(code) != nil else { return }
        busy = true; notice = ""
        Task {
            defer { busy = false }
            do { asking = try await logins.lookup(code); focus = nil } catch { notice = (error as? ApiError)?.message ?? Strings.Cli.checkFailed }
        }
    }

    private func decide(_ allow: Bool) {
        guard !busy else { return }
        busy = true; notice = ""
        Task {
            defer { busy = false }
            do { try await logins.decide(code, allow: allow); allowed = allow } catch { notice = (error as? ApiError)?.message ?? Strings.Cli.requestFailed }
        }
    }
}

/// The code field: two groups of four boxes over one hidden field, as `AuthCodeBoxes`. The field keeps what was typed (the
/// boxes show it formatted): rewriting a field while typing drops the next keys. Only something that cannot be a code —
/// a vowel, a digit, a ninth letter — is taken out of it.
private struct CliCodeField: View {
    @Binding var code: String
    let focus: FocusState<AuthFocus?>.Binding
    let submit: () -> Void
    var body: some View {
        let letters = Array(CliCode.format(code).replacingOccurrences(of: "-", with: ""))
        ZStack {
            TextField("", text: $code)
                .keyboardType(.asciiCapable).textInputAutocapitalization(.characters).autocorrectionDisabled()
                .submitLabel(.go).onSubmit(submit).focused(focus, equals: .code)
                .foregroundStyle(.clear).tint(.clear).accessibilityLabel(Strings.Cli.codeLabel).accessibilityValue(CliCode.format(code))
            HStack(spacing: 8) {
                group(letters, from: 0)
                Text("–").font(.system(size: 26, weight: .semibold, design: .monospaced)).foregroundStyle(Color(uiColor: .pairxMuted))
                group(letters, from: 4)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .contentShape(Rectangle()).onTapGesture { focus.wrappedValue = .code }
        .onChange(of: code) { value in
            let kept = CliCode.format(value).replacingOccurrences(of: "-", with: "")
            let typed = value.uppercased().filter { !"- \u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2015}".contains($0) }
            if typed.count != kept.count { code = CliCode.format(value) }
        }
    }

    private func group(_ letters: [Character], from start: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(start..<start + 4, id: \.self) { index in
                let current = focus.wrappedValue == .code && index == min(letters.count, 7)
                Text(index < letters.count ? String(letters[index]) : "")
                    .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    .frame(maxWidth: .infinity).frame(height: 56)
                    .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color(uiColor: .pairxAccent), lineWidth: current ? 2 : 0))
            }
        }
    }
}
