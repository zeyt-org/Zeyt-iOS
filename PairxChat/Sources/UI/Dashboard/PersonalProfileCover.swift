import SwiftUI
import CoreImage.CIFilterBuiltins

/// Reports where an edge of the profile is on the screen as it scrolls: the bar drops its fade and title while it is
/// over the cover. A preference from inside the scroll view reached the bar only once, with its default.
struct ProfileEdgeReader: View {
    let value: CGFloat
    let changed: (CGFloat) -> Void
    var body: some View {
        Color.clear.onAppear { changed(value) }.onChange(of: value) { changed($0) }
    }
}

/// The backdrop of my QR code: my avatar's colours lit from above, with the large faint logo.
struct ProfileCoverArt: View {
    let top: Color
    let bottom: Color
    let dark: Bool
    var body: some View {
        ZStack {
            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            // Light from above, and enough shade under the white name for a pale colour.
            RadialGradient(colors: [.white.opacity(0.18), .clear], center: UnitPoint(x: 0.5, y: 0), startRadius: 0, endRadius: 300)
            LinearGradient(colors: [.black.opacity(0.06), .black.opacity(dark ? 0.3 : 0.2)], startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .topTrailing) {
            // At the top, where there are no see-through buttons for its lines to show through.
            AppBrand.mark.resizable().scaledToFit().frame(width: 150, height: 150).foregroundStyle(.white.opacity(0.16))
                .offset(x: 26).padding(.top, 48)
        }
        .clipped()
        .opacity(dark ? 0.9 : 1)
    }
    /// One for the app: making a Core Image context is costly.
    fileprivate static let context = CIContext(options: [.cacheIntermediates: false])
}

/// My QR code: the cover's colours behind a white card with the code in my colour, the logo in
/// its middle and my name over it. Another phone's camera opens `zeyt.me/add/<code>`: in Pairx that is the friends
/// screen with the code typed in, and the person there sends the request.
struct ProfileQRSheet: View {
    @ObservedObject var model: PersonalPresentation
    @ObservedObject private var colors = AvatarColors.shared
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var scanError = ""
    private var snapshot: PersonalSnapshot { model.snapshot }
    /// The friend code does not change with the username, so a printed code keeps working.
    private var code: String? { snapshot.friendCode ?? snapshot.username }
    /// The demonstration has no code of its own: its QR code is the site's address, so nobody real is added by it.
    private var link: URL? { snapshot.dashboard.preview && code == nil ? URL(string: "https://\(Brand.site)/") : code.flatMap(FriendLink.url) }
    var body: some View {
        let pair = UIAvatarView.paletteGradient(forSeed: UIAvatarView.colorSeed(id: ChatRuntime.shared.session?.store.selfID, name: snapshot.dashboard.name))
        let ink = Self.ink(pair.bottom)
        NavigationStack {
            VStack(spacing: 22) {
                Spacer(minLength: 0)
                card(ink: ink)
                Text(Strings.Profile.qrHint)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.9)).multilineTextAlignment(.center).padding(.horizontal, 24)
                Spacer(minLength: 0)
                if let link {
                    VStack(spacing: 10) {
                        ShareLink(item: link, message: Text(Strings.Profile.qrShare)) {
                            Label(Strings.Chat.linkShare, systemImage: "square.and.arrow.up").font(.headline).foregroundStyle(Color(uiColor: ink))
                                .frame(maxWidth: .infinity, minHeight: 50).background(.white, in: Capsule())
                        }
                        Button {
                            UIPasteboard.general.url = link
                            if snapshot.dashboard.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                            withAnimation { copied = true }
                            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); withAnimation { copied = false } }
                        } label: {
                            Text(copied ? Strings.Invite.copied : Strings.Common.copyLink).font(.headline).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 50).background(.white.opacity(0.2), in: Capsule()).contentTransition(.opacity)
                        }.buttonStyle(.plain)
                        Button { scanContactQR() } label: {
                            Label(Strings.Contacts.scanQr, systemImage: "qrcode.viewfinder").font(.headline).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 50).background(.white.opacity(0.2), in: Capsule())
                        }.buttonStyle(.plain)
                        if !scanError.isEmpty {
                            Text(scanError).font(.footnote).foregroundStyle(.white.opacity(0.9)).multilineTextAlignment(.center)
                        }
                    }.padding(.horizontal, 24)
                }
            }.padding(.bottom, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    ProfileCoverArt(top: Color(uiColor: pair.top), bottom: Color(uiColor: pair.bottom), dark: snapshot.dashboard.dark)
                        .ignoresSafeArea()
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }.tint(.white).accessibilityLabel(Strings.Common.close)
                    }
                }
                .toolbarBackground(.hidden, for: .navigationBar).toolbarColorScheme(.dark, for: .navigationBar)
        }
        .presentationDragIndicator(.visible)
    }
    private func card(ink: UIColor) -> some View {
        VStack(spacing: 14) {
            Group {
                if let link, let image = Self.image(link.absoluteString, ink: ink) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .overlay {
                            // The code is drawn with the highest error correction, so its middle can hold the logo.
                            AppBrand.mark.resizable().scaledToFit().padding(2).foregroundStyle(Color(uiColor: ink))
                                .frame(width: 52, height: 52).background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .accessibilityLabel(Strings.Profile.qrLabel)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(width: 220, height: 220)
            VStack(spacing: 2) {
                Text(snapshot.dashboard.name).font(.title3.bold()).foregroundStyle(Color(uiColor: ink)).lineLimit(1)
                if let username = snapshot.username { Text("@" + username).font(.subheadline).foregroundStyle(.black.opacity(0.5)).lineLimit(1) }
                else if snapshot.dashboard.preview { Text(Strings.Profile.demo).font(.subheadline).foregroundStyle(.black.opacity(0.5)) }
            }
        }
        .padding(.top, 58).padding(.bottom, 22).padding(.horizontal, 24)
        .background(.white, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(alignment: .top) {
            PersonalAvatarImage(value: snapshot.avatar, name: snapshot.dashboard.name, size: 84)
                .background { Circle().fill(.white).frame(width: 94, height: 94) }
                .offset(y: -42)
        }
        .shadow(color: .black.opacity(0.15), radius: 24, y: 10)
        .padding(.top, 42)
    }
    private func scanContactQR() {
        ScreenFront.whenFree { host in scan(from: host) }
    }
    private func scan(from host: UIViewController) {
        scanError = ""
        Task {
            do {
                guard let raw = try await AppQRScanController.scan(from: host, hint: Strings.Contacts.scanQrHint) else { return }
                guard let parsed = ContactQRParser.parse(raw), let url = FriendLink.url(parsed) else {
                    scanError = Strings.Contacts.scanQrInvalid
                    return
                }
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    ScreenFront.tap { AppLinks.shared.open(url) }
                }
            } catch {
                scanError = error.localizedDescription
            }
        }
    }
    /// My colour, darkened until a camera reads it against white.
    private static func ink(_ color: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .black }
        return UIColor(red: r * 0.62, green: g * 0.62, blue: b * 0.62, alpha: 1)
    }
    /// The last code drawn: the sheet asks on every pass (a copy, the theme), and the code only changes with the link.
    @MainActor private static var drawn: (text: String, ink: UIColor, image: UIImage)?
    @MainActor private static func image(_ text: String, ink: UIColor) -> UIImage? {
        if let drawn, drawn.text == text, drawn.ink == ink { return drawn.image }
        guard let image = render(text, ink: ink) else { return nil }
        drawn = (text, ink, image)
        return image
    }
    private static func render(_ text: String, ink: UIColor) -> UIImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(text.utf8)
        code.correctionLevel = "H"
        let color = CIFilter.falseColor()
        color.inputImage = code.outputImage
        color.color0 = CIColor(color: ink)
        color.color1 = CIColor(color: .white)
        guard let output = color.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let image = ProfileCoverArt.context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
