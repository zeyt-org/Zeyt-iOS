import SwiftUI

/// The old device's side of confirming a new one: its camera reads the new device's QR, or it
/// shows 8 digits for a device without a camera; then «Войти на iPhone 17, Алматы?» with «Подтвердить» and «Это не я».
/// A sign-in after the password (`signIn`) was approved on «Новый вход»: 6 digits for it, with who signs in.
struct KeysApproveSheet: View {
    enum Start { case scan, code, signIn }
    @ObservedObject var keys: KeysStore
    let start: Start
    let close: () -> Void
    @State private var scanning = false
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        Group {
            if scanning {
                KeysScanView(title: Strings.Keys.scanTitle, hint: Strings.Keys.scanHint,
                             found: { text in scanning = false; keys.scan(text) }, close: { scanning = false; finish() })
            } else {
                step
            }
        }
        .holdsSheet(keys.approve == .sending)
        .onAppear {
            switch start {
            case .scan: if keys.approve == .idle { scanning = true }
            case .code: keys.showCode()
            case .signIn: break
            }
        }
    }

    private func finish() { keys.closeApprove(); close() }

    @ViewBuilder private var step: some View {
        switch keys.approve {
        case .asking(let approval): asking(approval)
        case .code(let code, let expires): codeStep(code, expires)
        case .signInCode(let code, let device, let wrong, let expires): signInCodeStep(code, device, wrong: wrong, expires)
        case .approved:
            result(Strings.Keys.approvedTitle, Strings.Keys.approvedNote, icon: "checkmark.shield.fill", tint: .green)
        case .denied:
            result(Strings.Keys.deniedTitle, Strings.Keys.deniedNote, icon: "xmark.shield.fill", tint: .red)
        case .failed(let message):
            AuthStep(title: Strings.Keys.approveFailed, subtitle: "", back: finish, closes: true) {
                AuthNotice(text: message)
            } actions: {
                AuthPrimaryButton(title: Strings.Common.retry) {
                    switch start {
                    case .scan: keys.closeApprove(); scanning = true
                    case .code: keys.showCode()
                    case .signIn: if let id = keys.signInLink { keys.approveSignIn(link: id) } else { finish() }
                    }
                }
            }
        case .idle, .starting, .checking, .sending:
            AuthStep(title: start == .code ? Strings.Keys.showCodeTitle : start == .signIn ? Strings.Keys.signInCodeTitle : Strings.Keys.scanTitle,
                     subtitle: "", back: finish, closes: true, busy: true) {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            } actions: { EmptyView() }
        }
    }

    private func asking(_ approval: KeysStore.Approval) -> some View {
        let device = approval.device
        return AuthStep(title: Self.askTitle(device), subtitle: Strings.Keys.askNote, back: finish, closes: true, busy: keys.approve == .sending) {
            deviceCard(device)
            warnings(device)
        } actions: {
            AuthPrimaryButton(title: device.method != nil ? Strings.Keys.approveSignIn : Strings.Keys.approve, busy: keys.approve == .sending) { keys.confirmApproval() }
            // As on the «Новый вход» sheet: the second action is a red glass button, not a line of red text.
            AuthSecondaryButton(title: Strings.Keys.notMe, destructive: true) { keys.deny(link: approval.id) }.disabled(keys.approve == .sending)
        }
    }

    /// The 6 digits for the device signing in, who it is, and the warning that nobody is ever to be told them.
    private func signInCodeStep(_ code: String, _ device: KeysAPI.LinkDevice, wrong: Bool, _ expires: Date) -> some View {
        AuthStep(title: Strings.Keys.signInCodeTitle, subtitle: Strings.Keys.signInCodeNote, back: finish, closes: true) {
            VStack(spacing: 14) {
                if wrong {
                    Label(Strings.Keys.signInCodeWrong, systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.orange).frame(maxWidth: .infinity)
                }
                Text(code.prefix(3) + " " + code.dropFirst(3))
                    .font(.system(size: 48, weight: .semibold, design: .rounded)).monospacedDigit().tracking(4)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                    .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(expires.timeIntervalSince(context.date)))
                    Text(Strings.Keys.codeValid(String(format: "%d:%02d", left / 60, left % 60))).font(.footnote).foregroundStyle(muted).monospacedDigit()
                }
                deviceCard(device)
                warnings(device, scan: false)
            }
        } actions: {
            if let id = keys.signInLink {
                AuthSecondaryButton(title: Strings.Keys.notMe, destructive: true) { keys.deny(link: id) }
            }
        }
    }

    static func askTitle(_ device: KeysAPI.LinkDevice) -> String {
        let name = device.name ?? platformName(device.platform)
        let place = [device.city, device.countryCode.flatMap { AppLanguage.locale.localizedString(forRegionCode: $0) }].compactMap { $0 }.joined(separator: ", ")
        return place.isEmpty ? Strings.Keys.askTitle(name) : Strings.Keys.askTitlePlace(name, place)
    }

    /// Who asks: the device, its system, the city and when it began.
    private func deviceCard(_ device: KeysAPI.LinkDevice) -> some View {
        let name = device.name ?? Self.platformName(device.platform)
        let place = [device.city, device.countryCode.flatMap { AppLanguage.locale.localizedString(forRegionCode: $0) }].compactMap { $0 }.joined(separator: ", ")
        return VStack(spacing: 0) {
            ProfileCell {
                Text(Strings.Sessions.device); Spacer(); Text(name).foregroundStyle(muted)
            }
            if let os = device.osVersion { ProfileDivider(inset: 16); ProfileCell { Text(Strings.Sessions.system); Spacer(); Text(os).foregroundStyle(muted) } }
            if !place.isEmpty { ProfileDivider(inset: 16); ProfileCell { Text(Strings.Sessions.location); Spacer(); Text(place).foregroundStyle(muted) } }
            if let at = device.signedInAt {
                ProfileDivider(inset: 16)
                ProfileCell {
                    Text(Strings.Sessions.firstSignIn); Spacer()
                    Text(at.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(AppLanguage.locale))).foregroundStyle(muted)
                }
            }
        }.background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// The red mark for another city and the warning against being talked into it.
    /// `scan`: the warning about scanning only one's own screen; the code's own note says never to tell it.
    @ViewBuilder private func warnings(_ device: KeysAPI.LinkDevice, scan: Bool = true) -> some View {
        // A QR someone talked the person into scanning, or a code into telling, comes from elsewhere.
        if device.cityMismatch {
            Label(Strings.Keys.cityMismatch, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.medium)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
        if scan {
            Label(Strings.Keys.phishingWarning, systemImage: "hand.raised.fill")
                .font(.footnote).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
    }

    private func codeStep(_ code: String, _ expires: Date) -> some View {
        AuthStep(title: Strings.Keys.showCodeTitle, subtitle: Strings.Keys.showCodeNote, back: finish, closes: true) {
            VStack(spacing: 14) {
                Text(code.prefix(4) + " " + code.dropFirst(4))
                    .font(.system(size: 44, weight: .semibold, design: .rounded)).monospacedDigit().tracking(2)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                    .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(expires.timeIntervalSince(context.date)))
                    Text(Strings.Keys.codeValid(String(format: "%d:%02d", left / 60, left % 60))).font(.footnote).foregroundStyle(muted).monospacedDigit()
                }
            }
        } actions: { EmptyView() }
    }

    private func result(_ title: String, _ note: String, icon: String, tint: Color) -> some View {
        AuthStep(title: title, subtitle: note, back: finish, closes: true) {
            Image(systemName: icon).font(.system(size: 64)).foregroundStyle(tint).frame(maxWidth: .infinity).padding(.top, 24).accessibilityHidden(true)
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done) { finish() }
        }
    }

    static func platformName(_ platform: String?) -> String {
        switch platform {
        case "ios": return "iPhone"
        case "android": return "Android"
        case "macos": return "Mac"
        case "windows": return "Windows"
        case "web": return Strings.Sessions.browser
        default: return Strings.Sessions.device
        }
    }
}

/// «Новый вход» (iOS 26, as Apple ID asks on an iPhone): a sheet from the bottom with who asks and from
/// where; «Одобрить» shows a code for a new device that types one, or opens the camera for an older build's QR; «Это не я»
/// ends that session. Swiping it away is «Позже».
struct NewSignInSheet: View {
    @ObservedObject var keys: KeysStore
    let approve: () -> Void
    let deny: () -> Void
    private var muted: Color { Color(uiColor: .pairxMuted) }

    private var device: String {
        guard let device = keys.waitingDevice else { return Strings.Keys.newSignInDevice }
        let name = device.name ?? KeysApproveSheet.platformName(device.platform)
        let country = device.countryCode.flatMap { AppLanguage.locale.localizedString(forRegionCode: $0) }
        return ([name] + [device.city ?? country].compactMap { $0 }).joined(separator: " · ")
    }
    private var symbol: String {
        switch keys.waitingDevice?.platform {
        case "macos", "windows": return "laptopcomputer"
        case "web": return "globe"
        default: return "iphone"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack { Spacer(); AuthBackButton(icon: "xmark") { keys.dismissWaiting() } }.padding(.horizontal, 16).padding(.top, 14)
            VStack(spacing: 10) {
                badge
                Text(Strings.Keys.newSignInTitle).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(device).font(.body.weight(.medium)).multilineTextAlignment(.center)
                if keys.waitingDevice?.cityMismatch == true {
                    Label(Strings.Keys.cityMismatch, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.medium)).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                Text(keys.waitingCode ? Strings.Keys.newSignInCode : Strings.Keys.newSignInScan).font(.subheadline).foregroundStyle(muted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 28).padding(.top, 2)
            Spacer(minLength: 20)
            VStack(spacing: 12) {
                AuthPrimaryButton(title: Strings.Keys.approveSignIn, action: approve)
                AuthSecondaryButton(title: Strings.Keys.notMe, destructive: true, action: deny)
            }
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .presentationDetents([.height(470)])
        .presentationDragIndicator(.hidden)
    }

    /// On the sheet's own glass a second glass is lost: a quiet filled circle, as Settings draws its icons.
    private var badge: some View {
        Image(systemName: symbol).font(.system(size: 30, weight: .medium)).foregroundStyle(Color(uiColor: .pairxText))
            .frame(width: 72, height: 72).background(Color.primary.opacity(0.1), in: Circle()).accessibilityHidden(true)
    }
}
