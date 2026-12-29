import SwiftUI

/// Building blocks of the sign-in and sign-up steps: one question per screen on the Pairx background, a large title,
/// big rounded fields, and the main action pinned above the keyboard.
struct AuthStep<Fields: View, Actions: View>: View {
    /// 32 pt at the default text size, larger with Dynamic Type.
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 32
    /// At the accessibility text sizes two buttons take half of the screen: pinned, they covered the step's own words. They
    /// come at the end of what is scrolled there.
    @Environment(\.dynamicTypeSize) private var typeSize
    private var pinned: Bool { !typeSize.isAccessibilitySize }
    /// At those sizes «восстановления» alone is wider than an iPhone, and its last letter went to a line of its own: the
    /// title is as much smaller as its longest word needs.
    private var fittingTitle: CGFloat {
        guard !pinned else { return titleSize }
        let font = UIFont.systemFont(ofSize: titleSize, weight: .bold)
        let widest = title.split(whereSeparator: \.isWhitespace).map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let room = UIScreen.main.bounds.width - 48
        return widest > room ? (titleSize * room / widest).rounded(.down) : titleSize
    }
    let title: String
    let subtitle: String
    var back: (() -> Void)?
    /// In a sheet the corner button closes it instead of going back.
    var closes = false
    var busy = false
    /// A step that may be put off («Позже»): a glass ✕ in the top right corner, as iOS 26's own sheets have.
    var close: (() -> Void)? = nil
    @ViewBuilder let fields: () -> Fields
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: fittingTitle, weight: .bold)).tracking(pinned ? -0.8 : 0).accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.body).foregroundStyle(Color(uiColor: .pairxMuted)).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 12) { fields() }.padding(.top, 28)
                if !pinned { VStack(spacing: 14) { actions() }.padding(.top, 32).padding(.bottom, 24) }
            }.padding(.horizontal, 24).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                if let back { AuthBackButton(icon: closes ? "xmark" : "chevron.left", action: back).disabled(busy) }
                Spacer()
                if let close { AuthBackButton(icon: "xmark", action: close).disabled(busy) }
            }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8).frame(minHeight: 52)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinned { VStack(spacing: 14) { actions() }.padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 12) }
        }
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
        .wholeWords()
    }
}
extension View {
    /// Words go to the next line whole. Where iOS 26 splits a Russian word between lines it may count a line too few, and the
    /// end of the text is cut with «…», whatever `fixedSize` says; without splitting it is counted right.
    @ViewBuilder func wholeWords() -> some View {
        if #available(iOS 17.0, *) { typesettingLanguage(.init(languageCode: .english)) } else { self }
    }
}

/// `interactiveDismissDisabled` for sheets inside a sheet: of two such modifiers the outer one wins (seen on iOS 26.5), and a
/// step with a recovery code on it went away with a swipe. Here either of them holds the sheet: the inner one tells the
/// outer ones, and each keeps the sheet while it or anything inside asks to.
private struct SheetHold: ViewModifier {
    private struct Key: PreferenceKey {
        static let defaultValue = false
        static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
    }
    let on: Bool
    @State private var inside = false
    func body(content: Content) -> some View {
        content
            .onPreferenceChange(Key.self) { inside = $0 }
            .transformPreference(Key.self) { $0 = $0 || on }
            .interactiveDismissDisabled(on || inside)
    }
}
extension View {
    /// The sheet does not close by a swipe while `on`; also when this view is a part of another view's sheet.
    func holdsSheet(_ on: Bool) -> some View { modifier(SheetHold(on: on)) }
}

struct AuthBackButton: View {
    var icon = "chevron.left"
    let action: () -> Void
    var body: some View {
        let button = Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
        }.accessibilityLabel(icon == "xmark" ? Strings.Common.close : Strings.Common.back).tint(Color(uiColor: .pairxText))
        if #available(iOS 26.0, *) { button.buttonStyle(.glass).buttonBorderShape(.circle) }
        else { button.buttonStyle(.bordered).clipShape(Circle()) }
    }
}

/// The step's main action: full width, Liquid Glass in the accent colour with white text.
struct AuthPrimaryButton: View {
    let title: String
    var busy = false
    var enabled = true
    /// Red, for an action that deletes something.
    var destructive = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(Color(uiColor: .pairxMuted)) }
                Text(busy ? Strings.Common.pleaseWait : title).font(.body.weight(.semibold))
            }.frame(maxWidth: .infinity).frame(minHeight: 30)
                // A disabled glass button turns grey: white text would vanish on it.
                .foregroundStyle(busy || !enabled ? Color(uiColor: .pairxMuted) : .friendsOnAccentFill)
        }.tint(destructive ? Color.red : .friendsAccentFill).appButton(prominent: true).disabled(busy || !enabled)
    }
}

/// The step's one other action: full width, plain Liquid Glass under the main one. A step has at most one; more go into
/// [AuthOtherWays] instead of a column of links.
struct AuthSecondaryButton: View {
    let title: String
    var destructive = false
    let action: () -> Void
    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity).frame(minHeight: 30)
        }
        .tint(destructive ? Color.red : Color(uiColor: .pairxText)).appButton()
    }
}

/// «Другие способы»: the ways that are not the step's own, in the system's glass menu, as iOS 26 keeps a screen to one
/// thing to do.
struct AuthOtherWays<Items: View>: View {
    var title = Strings.Keys.otherWays
    @ViewBuilder let items: () -> Items
    var body: some View {
        Menu { items() } label: {
            Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity).frame(minHeight: 30)
        }
        .tint(Color(uiColor: .pairxText)).appButton()
    }
}

/// A QR code on a card of glass, as the Wallet shows a pass's code: black on white inside, so every camera reads it.
struct AuthQRCard: View {
    let text: String
    var side: CGFloat = 220
    var body: some View {
        let code = KeysQRImage(text: text, side: side).id(text).transition(.opacity)
        HStack {
            Spacer()
            if #available(iOS 26.0, *) {
                code.padding(10).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            } else {
                code
            }
            Spacer()
        }
        .animation(.easeInOut(duration: 0.25), value: text)
    }
}

/// «Войти с Face ID»: the other way on the sign-in step, a link with the system's mark under the fields.
struct AuthPasskeyButton: View {
    var busy = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(Strings.Passkey.signIn(PasskeyDevice.biometry), systemImage: PasskeyDevice.biometry == "Touch ID" ? "touchid" : "faceid")
                .font(.subheadline.weight(.medium)).lineLimit(1).frame(minHeight: 30)
        }.foregroundStyle(Color(uiColor: .pairxAccent)).disabled(busy)
    }
}

/// The address check before a code is asked for: something@domain.zone; the server checks it for real.
enum AuthEmail {
    static func looksValid(_ value: String) -> Bool {
        let email = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
    }
}

/// Which field of a step has the keyboard.
enum AuthFocus: Hashable { case name, email, password, newPassword, login, code }

/// A large rounded field; passwords get an eye to show what was typed.
struct AuthField: View {
    let placeholder: String
    @Binding var text: String
    let focus: FocusState<AuthFocus?>.Binding
    let id: AuthFocus
    var kind: Kind = .plain
    var content: UITextContentType?
    var submit: SubmitLabel = .next
    var onSubmit: () -> Void = {}
    /// `code`: letters and digits as they are typed, in capitals (the recovery code).
    enum Kind { case plain, email, password, number, code }
    @State private var revealed = false
    var body: some View {
        HStack(spacing: 8) {
            Group {
                if kind == .password && !revealed {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                        .keyboardType(kind == .email ? .emailAddress : kind == .number ? .numberPad : .default)
                        .textInputAutocapitalization(kind == .plain ? .words : kind == .code ? .characters : .never).autocorrectionDisabled(kind != .plain)
                }
            }.textContentType(content).submitLabel(submit).onSubmit(onSubmit).font(.body).focused(focus, equals: id)
            if kind == .password {
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye").foregroundStyle(Color(uiColor: .pairxMuted)).frame(width: 32, height: 32)
                }.buttonStyle(.plain).accessibilityLabel(revealed ? Strings.Auth.passwordHide : Strings.Auth.passwordShow)
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 56)
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(uiColor: .pairxAccent).opacity(focus.wrappedValue == id ? 0.9 : 0), lineWidth: 1.5))
        .contentShape(Rectangle()).onTapGesture { focus.wrappedValue = id }
    }
}

/// Six boxes over one hidden field: the code from a letter is filled in by the keyboard's suggestion as well.
struct AuthCodeBoxes: View {
    @Binding var code: String
    let focus: FocusState<AuthFocus?>.Binding
    var body: some View {
        ZStack {
            TextField("", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode).focused(focus, equals: .code)
                .foregroundStyle(.clear).tint(.clear).accessibilityLabel(Strings.Auth.codeField)
            HStack(spacing: 10) {
                ForEach(0..<6, id: \.self) { index in
                    let characters = Array(code)
                    let current = focus.wrappedValue == .code && index == min(characters.count, 5)
                    Text(index < characters.count ? String(characters[index]) : "")
                        .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                        .frame(maxWidth: .infinity).frame(height: 58)
                        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(uiColor: .pairxAccent), lineWidth: current ? 2 : 0))
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .contentShape(Rectangle()).onTapGesture { focus.wrappedValue = .code }
        .onChange(of: code) { value in
            let digits = String(value.filter(\.isNumber).prefix(6))
            if digits != value { code = digits }
        }
    }
}

/// "Отправить снова" that becomes available a minute after the last letter.
struct AuthResend: View {
    let sentAt: Date
    var busy = false
    let action: () -> Void
    var body: some View {
        TimelineView(.periodic(from: sentAt, by: 1)) { context in
            let left = max(0, 60 - Int(context.date.timeIntervalSince(sentAt)))
            Button(left > 0 ? Strings.Auth.codeResendIn("0:" + String(format: "%02d", left)) : Strings.Auth.codeResend, action: action)
                .font(.subheadline.weight(.medium)).disabled(left > 0 || busy)
                .foregroundStyle(left > 0 ? Color(uiColor: .pairxMuted) : Color(uiColor: .pairxAccent))
        }
    }
}

/// One checkbox for both documents; the links in its text open them. Zeyt's by default, Pairx's in its consent sheet.
struct AuthConsent: View {
    @Binding var accepted: Bool
    var text = Strings.Auth.consentText
    var label = Strings.Auth.consentLabel
    let read: (String) -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button { accepted.toggle() } label: {
                Image(systemName: accepted ? "checkmark.circle.fill" : "circle").font(.system(size: 22))
                    .foregroundStyle(accepted ? Color(uiColor: .pairxAccent) : Color(uiColor: .pairxMuted)).frame(width: 30, height: 30)
                    // A finger-sized target around the small circle; the layout stays as it was.
                    .frame(width: 44, height: 44).contentShape(Rectangle()).padding(-7)
            }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(accepted ? .isSelected : [])
            Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
                .font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted)).pairxTint().padding(.top, 5)
                .environment(\.openURL, OpenURLAction { url in read(url.absoluteString.replacingOccurrences(of: "pairx-legal:", with: "")); return .handled })
        }.padding(.top, 6)
    }
}

/// A plain text action in the accent colour.
struct AuthLink: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(title, action: action).font(.subheadline.weight(.medium)).foregroundStyle(Color(uiColor: .pairxAccent))
    }
}

/// The server's answer under the fields.
struct AuthNotice: View {
    let text: String
    var body: some View {
        if !text.isEmpty {
            Label(text, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.red).padding(.top, 4)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}
