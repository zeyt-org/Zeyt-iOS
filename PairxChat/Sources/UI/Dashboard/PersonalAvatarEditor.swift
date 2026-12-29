import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

/// The avatar in the profile header, set the way messengers do it: a tap offers a new photo or removing the current one
/// (with no photo yet it opens the gallery at once), the photo is framed full screen, and the header shows it while it uploads.
struct PersonalAvatarButton: View {
    @ObservedObject var model: PersonalPresentation
    var size: CGFloat = 112
    /// Words under the photo that open the same menu, as the system's contact editor has («Изменить фото»).
    var caption: String?
    /// On the profile itself the photo opens to look at (or my stories, when there are any) and is changed in «Изменить»;
    /// only a profile without a photo picks one right here.
    var viewOnly = false
    @State private var choosing = false
    @State private var picked: UIImage?
    @State private var framing: Framing?
    @State private var confirmDelete = false
    /// The framed photo, shown until the upload ends.
    @State private var pending: UIImage?
    /// The avatar revision when a change was sent; the upload failed if it is still the same when the work ends.
    @State private var sentAt: Int?
    @State private var failure = ""
    /// My active stories ring the photo; the photo's menu then opens them first (UI/Stories).
    @StateObject private var stories = MyStoriesRing()
    private struct Framing: Identifiable { let id = UUID(); let image: UIImage }
    private var snapshot: PersonalSnapshot { model.snapshot }

    var body: some View {
        VStack(spacing: 8) {
            Group {
                if viewOnly {
                    Button { look() } label: { label(ring: stories.ring) }.padding(stories.ring == nil ? 0 : -6)
                } else if let ring = stories.ring {
                    Menu {
                        Button { stories.open() } label: { Label(Strings.Avatar.openStory, systemImage: "play.circle") }
                        Button { choose() } label: { Label(Strings.Space.choosePhoto, systemImage: "photo.on.rectangle") }
                        if snapshot.avatar != nil || pending != nil {
                            Button(role: .destructive) { confirmDelete = true } label: { Label(Strings.Space.removePhoto, systemImage: "trash") }
                        }
                    } label: {
                        // The ring sits inside the label, so the menu's press highlight does not cut it off; the outer
                        // padding keeps the header's layout the same as without a ring.
                        label(ring: ring)
                    }.menuStyle(.button).padding(-6)
                } else if snapshot.avatar == nil && pending == nil {
                    Button { choose() } label: { label(ring: nil) }
                } else {
                    Menu {
                        Button { choose() } label: { Label(Strings.Space.choosePhoto, systemImage: "photo.on.rectangle") }
                        Button(role: .destructive) { confirmDelete = true } label: { Label(Strings.Space.removePhoto, systemImage: "trash") }
                    } label: { label(ring: nil) }.menuStyle(.button)
                }
            }.buttonStyle(.plain).disabled(!viewOnly && (snapshot.dashboard.busy || pending != nil))
                .accessibilityLabel(viewOnly ? Strings.Profile.photo : Strings.Avatar.change)
            if !failure.isEmpty { Text(failure).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center).transition(.opacity) }
        }
        .sheet(isPresented: $choosing, onDismiss: {
            // The framing screen opens once the gallery has gone; presenting it from the picker's callback would collide.
            if let picked { framing = Framing(image: picked); self.picked = nil }
        }) {
            PersonalPhotoPicker { result in
                switch result {
                case .success(let image): picked = image
                // The system's own errors may come in another language: they get the app's words.
                case .failure(let error): show((error as? PersonalPhotoError)?.errorDescription ?? Strings.Avatar.openFailed)
                }
                choosing = false
            }.ignoresSafeArea()
        }
        .fullScreenCover(item: $framing) { source in
            PersonalAvatarCropper(image: source.image) { framing = nil } choose: { image, jpeg in
                framing = nil
                send(jpeg.base64EncodedString(), shown: image)
            }
        }
        .alert(Strings.Avatar.removeQuestion, isPresented: $confirmDelete) {
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Space.removePhoto, role: .destructive) { send(nil, shown: nil) }
        } message: { Text(Strings.Avatar.removeNote) }
        .onChange(of: snapshot.dashboard.busy) { busy in
            guard !busy, let sent = sentAt else { return }
            sentAt = nil; pending = nil
            if snapshot.avatarRevision == sent { show(snapshot.dashboard.notice.isEmpty ? Strings.Avatar.saveFailed : snapshot.dashboard.notice) }
        }
        .onChange(of: snapshot.visible) { visible in if !visible { choosing = false; confirmDelete = false } }
        .onAppear { stories.start() }
        .onDisappear { stories.stop() }
    }

    /// The face and, when given, the caption under it: one target for the finger. With a ring the face keeps 6 pt
    /// around it inside the label, so the menu's press highlight does not cut the ring off.
    private func label(ring: StoryRing?) -> some View {
        VStack(spacing: 10) {
            face(ring: ring).padding(ring == nil ? 0 : 6)
            if let caption { Text(caption).font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxAccent)) }
        }.contentShape(Rectangle())
    }
    /// The photo, my stories' ring around it and the camera mark on top of the ring.
    private func face(ring: StoryRing?) -> some View {
        ZStack {
            if let pending {
                Image(uiImage: pending).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
                Circle().fill(.black.opacity(0.3)).frame(width: size, height: size)
                ProgressView().tint(.white)
            } else {
                PersonalAvatarImage(value: snapshot.avatar, name: snapshot.dashboard.name, size: size)
            }
        }.overlay {
            if let ring { StoryRingCircle(ring: ring).padding(-6) }
        }.overlay(alignment: .bottomTrailing) {
            if !viewOnly || (snapshot.avatar == nil && pending == nil && stories.ring == nil) { badge }
        }
    }
    /// In the editor the mark is solid: the face there is a menu's label, and on iOS 27 the mark's glass came out as large
    /// as the photo and below it, over the caption (not seen on iOS 26.5).
    @ViewBuilder private var badge: some View {
        let camera = Image(systemName: "camera.fill").font(.footnote)
        if viewOnly {
            camera.padding(8).modifier(AvatarBadgeGlass())
        } else {
            // The rim is a larger circle behind, not a stroke: the fill's edge showed through around a stroke. The mark
            // does not grow with the text, or at the largest sizes it covers the photo.
            camera.dynamicTypeSize(.large).foregroundStyle(Color(uiColor: .pairxOnAccentFill)).frame(width: 28, height: 28)
                .background(Color(uiColor: .pairxAccentFill), in: Circle())
                .padding(2).background(Color(uiColor: .appBackground), in: Circle())
        }
    }
    /// With stories the photo opens them, as a ring around a photo does everywhere; without, the photo itself.
    private func look() {
        if stories.ring != nil { stories.open(); return }
        // Without a photo there is nothing to look at: the gallery opens, as in «Изменить».
        guard let value = snapshot.avatar else { if pending == nil, !snapshot.dashboard.busy { choose() }; return }
        let name = snapshot.dashboard.name
        Task { if let image = await PeerPhotoViewer.load(value) { PeerPhotoViewer.present(image, name: name) } }
    }
    private func choose() { failure = ""; choosing = true }
    private func show(_ message: String) {
        withAnimation { failure = message }
        Task { try? await Task.sleep(nanoseconds: 4_000_000_000); withAnimation { if failure == message { failure = "" } } }
    }
    /// A base64 JPEG sets the avatar, nil removes it.
    private func send(_ image: String?, shown: UIImage?) {
        let revision = snapshot.avatarRevision
        guard model.setAvatar(image) else { return }
        failure = ""; pending = shown; sentAt = revision
        // The host may drop the change without starting work (it is offline or busy): then nothing is left waiting.
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if sentAt == revision, !snapshot.dashboard.busy, snapshot.avatarRevision == revision { sentAt = nil; pending = nil }
        }
    }
}

/// Moves and scales a photo under a round window, full screen, as messengers frame an avatar. The photo always covers
/// the window: past the edge or the zoom limits a gesture meets resistance and the photo springs back when released.
struct PersonalAvatarCropper: View {
    let image: UIImage
    /// The longest side of the framed photo in pixels; a smaller cut is not stretched past 512.
    var side = 512.0
    let cancel: () -> Void
    let choose: (UIImage, Data) -> Void
    @State private var zoom = 1.0
    @State private var offset = CGSize.zero
    @State private var viewport = 0.0
    @GestureState(resetTransaction: Transaction(animation: Self.spring)) private var pinch = 1.0
    @GestureState(resetTransaction: Transaction(animation: Self.spring)) private var drag = CGSize.zero
    @State private var failed = false
    private static let spring = Animation.spring(response: 0.35, dampingFraction: 0.86)
    private var width: Double { image.size.width }
    private var height: Double { image.size.height }

    var body: some View {
        // Two buttons over the photo, which fills the screen behind them. Under a sheet the screen gets the system's
        // safe area, over a pushed page it comes as zero: the buttons stand 8 pt over the home indicator either way.
        GeometryReader { proxy in
            VStack {
                // No caption: the round window says what to do. Words appear only when the photo could not be processed.
                if failed { Text(Strings.Avatar.processFailed).font(.headline).foregroundStyle(.white).padding(.top, 12 + max(0, topInset - proxy.safeAreaInsets.top)) }
                Spacer()
                HStack {
                    Button(action: cancel) { Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 30, height: 30) }
                        .modifier(CropperGlass(prominent: false)).accessibilityLabel(Strings.Common.cancel)
                    Spacer()
                    Button { finish() } label: { Image(systemName: "checkmark").font(.title3.weight(.semibold)).foregroundStyle(CropperGlass.ink).frame(width: 30, height: 30) }
                        .modifier(CropperGlass(prominent: true)).accessibilityLabel(Strings.Chat.selectShort)
                }.padding(.horizontal, 24).padding(.bottom, 8 + max(0, homeIndicator - proxy.safeAreaInsets.bottom))
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { stage }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
    }
    /// The window's own insets: what the buttons and the words keep clear of when the screen's safe area comes as zero.
    private var windowInsets: UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow }?.safeAreaInsets ?? UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
    }
    private var homeIndicator: CGFloat { windowInsets.bottom }
    private var topInset: CGFloat { windowInsets.top }
    /// The photo under the round window, with the gestures that move and scale it.
    private var stage: some View {
        GeometryReader { proxy in
            let side = max(1, min(proxy.size.width, proxy.size.height) - 32)
            let window = CGRect(x: (proxy.size.width - side) / 2, y: (proxy.size.height - side) / 2, width: side, height: side)
            let shown = placement(side)
            ZStack {
                Image(uiImage: image).resizable().interpolation(.high)
                    .frame(width: shown.size.width, height: shown.size.height)
                    .offset(shown.offset)
                    .position(x: window.midX, y: window.midY)
                Path { path in path.addRect(CGRect(origin: .zero, size: proxy.size)); path.addEllipse(in: window) }
                    .fill(Color.black.opacity(0.62), style: FillStyle(eoFill: true))
                Circle().stroke(Color.white.opacity(0.35), lineWidth: 1).frame(width: side, height: side).position(x: window.midX, y: window.midY)
            }
            .allowsHitTesting(false)
            .onAppear { viewport = side }.onChange(of: side) { viewport = $0 }
        }
        .contentShape(Rectangle())
        .gesture(SimultaneousGesture(
            DragGesture(minimumDistance: 1).updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in settle(scale: 1, translation: value.translation) },
            MagnificationGesture().updating($pinch) { value, state, _ in state = value }
                .onEnded { value in settle(scale: value, translation: .zero) }))
        .onTapGesture(count: 2) { toggleZoom() }
        .accessibilityElement()
        .accessibilityLabel(Strings.Avatar.photo)
        .accessibilityHint(Strings.Avatar.cropHint)
        .accessibilityAdjustableAction { direction in
            settle(scale: direction == .increment ? 1.25 : 0.8, translation: .zero)
        }
        .accessibilityAction(named: Strings.Avatar.moveLeft) { settle(scale: 1, translation: CGSize(width: -40, height: 0)) }
        .accessibilityAction(named: Strings.Avatar.moveRight) { settle(scale: 1, translation: CGSize(width: 40, height: 0)) }
        .accessibilityAction(named: Strings.Avatar.moveUp) { settle(scale: 1, translation: CGSize(width: 0, height: -40)) }
        .accessibilityAction(named: Strings.Avatar.moveDown) { settle(scale: 1, translation: CGSize(width: 0, height: 40)) }
        .ignoresSafeArea()
    }

    /// Where the photo stands while the fingers move: the committed frame plus the gesture, with resistance past the limits.
    private func placement(_ side: Double) -> (size: CGSize, offset: CGSize) {
        let live = ProfileCropMotion.elastic(zoom * pinch, ProfileCropMotion.zoom, give: 0.4)
        // Zooming keeps the point under the window's centre in place.
        let ratio = live / zoom
        let limit = ProfileCropMotion.limit(width: width, height: height, viewport: side, zoom: live)
        let x = ProfileCropMotion.elastic(offset.width * ratio + drag.width, -limit.x...limit.x, give: 0.35)
        let y = ProfileCropMotion.elastic(offset.height * ratio + drag.height, -limit.y...limit.y, give: 0.35)
        let scale = side / min(width, height) * live
        return (CGSize(width: width * scale, height: height * scale), CGSize(width: x, height: y))
    }
    /// Commits a finished gesture inside the limits; the photo springs there from wherever the gesture left it.
    private func settle(scale: Double, translation: CGSize) {
        guard viewport > 0 else { return }
        let next = ProfileCropMotion.clamp(zoom * scale, ProfileCropMotion.zoom)
        let ratio = next / zoom
        let limit = ProfileCropMotion.limit(width: width, height: height, viewport: viewport, zoom: next)
        withAnimation(Self.spring) {
            zoom = next
            offset = CGSize(width: ProfileCropMotion.clamp(offset.width * ratio + translation.width, -limit.x...limit.x),
                            height: ProfileCropMotion.clamp(offset.height * ratio + translation.height, -limit.y...limit.y))
        }
    }
    private func toggleZoom() {
        if zoom > 1.01 { withAnimation(Self.spring) { zoom = 1; offset = .zero } } else { settle(scale: 2.5, translation: .zero) }
    }
    private func finish() {
        let crop = ProfileCropGeometry(width: width, height: height, viewport: viewport, zoom: zoom, x: offset.width, y: offset.height)
        guard viewport > 0, let cgImage = image.cgImage?.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.side, height: crop.side)) else { failed = true; return }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let edge = min(side, max(512, crop.side))
        let framed = UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: edge, height: edge))
            UIImage(cgImage: cgImage).draw(in: CGRect(x: 0, y: 0, width: edge, height: edge))
        }
        guard let jpeg = framed.jpegData(compressionQuality: 0.8) else { failed = true; return }
        choose(framed, jpeg)
    }
}

extension View {
    /// The gallery and then the framing screen, for a photo shown in a circle (a group, a community): `choose` gets
    /// the framed square as JPEG, `failed` is called when the picked file cannot be opened.
    func framedPhotoPicker(isPresented: Binding<Bool>, failed: @escaping () -> Void = {}, choose: @escaping (Data) -> Void) -> some View {
        modifier(FramedPhotoPicker(picking: isPresented, failed: failed, choose: choose))
    }
}
private struct FramedPhotoPicker: ViewModifier {
    @Binding var picking: Bool
    let failed: () -> Void
    let choose: (Data) -> Void
    @State private var picked: PhotosPickerItem?
    @State private var framing: Framing?
    /// The photo picked last: one before it, read longer (from iCloud), does not come over it.
    @State private var run = 0
    private struct Framing: Identifiable { let id = UUID(); let image: UIImage }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
            .onChange(of: picked) { item in
                guard let item else { return }
                picked = nil
                self.run += 1
                let run = self.run
                Task {
                    let started = Date()
                    let data = try? await item.loadTransferable(type: Data.self)
                    let image = await Task.detached { data.flatMap { try? PersonalPhotoPicker.normalize($0) } }.value
                    guard run == self.run else { return }
                    guard let image else { failed(); return }
                    // The framing screen opens once the gallery has gone; presenting it sooner would collide.
                    let left = 0.6 - Date().timeIntervalSince(started)
                    if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
                    guard run == self.run else { return }
                    ScreenFront.tap { framing = Framing(image: image) }
                }
            }
            .fullScreenCover(item: $framing) { source in
                PersonalAvatarCropper(image: source.image, side: 1024) { framing = nil } choose: { _, jpeg in
                    framing = nil
                    choose(jpeg)
                }
            }
    }
}

/// The framing screen's round controls: Liquid Glass on iOS 26, as the system's own editors, bordered before it.
private struct CropperGlass: ViewModifier {
    let prominent: Bool
    /// The screen is always dark, and so are its colours by name: the glass took its fill from the system's light theme and
    /// the ✓ from the screen's dark one, black on black.
    private static let dark = UITraitCollection(userInterfaceStyle: .dark)
    private let fill = Color(uiColor: UIColor.pairxAccentFill.resolvedColor(with: dark))
    static let ink = Color(uiColor: UIColor.pairxOnAccentFill.resolvedColor(with: dark))
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { content.buttonStyle(.glassProminent).buttonBorderShape(.circle).controlSize(.large).tint(fill) }
            else { content.buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large).tint(.white) }
        } else if prominent {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).tint(fill)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large).tint(.white)
        }
    }
}
/// The camera mark on a photo that can be changed (the profile, a group): Liquid Glass, material before iOS 26.
/// Not inside a `Menu`'s label: see `PersonalAvatarButton.badge`.
struct AvatarBadgeGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.glassEffect(.regular, in: Circle()) } else { content.background(.regularMaterial, in: Circle()) }
    }
}
private enum PersonalPhotoError: LocalizedError {
    case invalid, tooLarge
    var errorDescription: String? { self == .tooLarge ? Strings.Avatar.tooLarge : Strings.Avatar.openFailed }
}
private struct PersonalPhotoPicker: UIViewControllerRepresentable {
    let completion: (Result<UIImage?, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared()); config.filter = .images; config.selectionLimit = 1
        let controller = PHPickerViewController(configuration: config); controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}
    static func normalize(_ data: Data) throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0 else { throw PersonalPhotoError.invalid }
        guard width.doubleValue * height.doubleValue <= 50_000_000 else { throw PersonalPhotoError.tooLarge }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw PersonalPhotoError.invalid }
        return UIImage(cgImage: thumbnail)
    }
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let completion: (Result<UIImage?, Error>) -> Void
        init(_ completion: @escaping (Result<UIImage?, Error>) -> Void) { self.completion = completion }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let result = results.first else { completion(.success(nil)); return }
            result.itemProvider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [completion] url, error in
                let result: Result<UIImage?, Error>
                do {
                    if let error { throw error }
                    guard let url else { throw PersonalPhotoError.invalid }
                    result = .success(try PersonalPhotoPicker.normalize(Data(contentsOf: url, options: .mappedIfSafe)))
                } catch { result = .failure(error) }
                DispatchQueue.main.async { completion(result) }
            }
        }
    }
}
