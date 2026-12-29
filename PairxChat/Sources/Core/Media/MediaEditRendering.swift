import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Applies a MediaEdit when the item is sent, and for the editor's preview: one Core Image pipeline for a photo and for
/// every frame of a video — the frame (turned, flipped, straightened), its crop scaled to the size sent, light and colour,
/// then the drawing and the text over it.
public enum MediaEditRendering {
    /// One context for every render: Core Image keeps its caches and, on a phone, the GPU.
    public static let context = CIContext(options: [.cacheIntermediates: false])

    /// How large to decode the original so that the crop still reaches the photo's long edge, within a bound that keeps
    /// a 48 MP photo from taking hundreds of megabytes.
    public static func decodeEdge(for edit: MediaEdit, longEdge: Int, bound: Int = 4096) -> Int {
        let zoom = MediaEdit.straightenScale(edit.straighten, frame: CGSize(width: 1, height: 1))
        let side = min(edit.crop.width, edit.crop.height) / zoom
        guard edit.changesGeometry, side > 0 else { return longEdge }
        return min(bound, Int((CGFloat(longEdge) / max(side, MediaEdit.minimumCropSide)).rounded(.up)))
    }

    /// The upright original of a file, decoded with its long edge at most `maxEdge`.
    public static func decode(_ url: URL, maxEdge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The size of the picture sent for an upright original of `size`: the crop of the frame, its long edge at most
    /// `longEdge`, in whole pixels.
    public static func outputSize(_ size: CGSize, edit: MediaEdit, longEdge: Int) -> CGSize {
        let cropped = edit.outputSize(size)
        let scale = min(1, CGFloat(longEdge) / max(cropped.width, cropped.height, 1))
        return CGSize(width: max(1, (cropped.width * scale).rounded()), height: max(1, (cropped.height * scale).rounded()))
    }

    /// Maps a point of the frame of an original of `size` (pixels, top-left origin) to the picture sent at `output`.
    public static func overlayTransform(_ size: CGSize, edit: MediaEdit, output: CGSize) -> CGAffineTransform {
        let frame = edit.turnedSize(size)
        let crop = CGRect(x: edit.crop.minX * frame.width, y: edit.crop.minY * frame.height, width: edit.crop.width * frame.width, height: edit.crop.height * frame.height)
        guard crop.width > 0, crop.height > 0 else { return .identity }
        return CGAffineTransform(translationX: -crop.minX, y: -crop.minY).concatenating(CGAffineTransform(scaleX: output.width / crop.width, y: output.height / crop.height))
    }

    // MARK: The pipeline

    /// `image` (upright, its extent at the origin) as edited, `output` pixels large; `overlay` (the drawing and the text
    /// already drawn at `output`) laid over it. Without a crop of its own the frame is cropped as `edit` says.
    public static func pipeline(_ image: CIImage, edit: MediaEdit, output: CGSize, overlay: CIImage? = nil, includeCrop: Bool = true) -> CIImage {
        let size = image.extent.size
        let frame = edit.turnedSize(size)
        // Clamped first, so the frame's edges take the picture's own edge pixels and never a dark fringe.
        var picture = image.clampedToExtent().transformed(by: frameTransform(size, edit: edit))
        // The straightened picture fills its frame; outside it nothing is shown.
        picture = picture.cropped(to: CGRect(origin: .zero, size: frame))
        let crop: CGRect
        if includeCrop {
            // The crop counts from the top left, Core Image from the bottom left.
            crop = CGRect(x: edit.crop.minX * frame.width, y: (1 - edit.crop.maxY) * frame.height, width: edit.crop.width * frame.width, height: edit.crop.height * frame.height)
        } else { crop = CGRect(origin: .zero, size: frame) }
        picture = picture.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        if crop.width > 0, crop.height > 0, abs(output.width - crop.width) > 0.5 || abs(output.height - crop.height) > 0.5 {
            let scale = output.height / crop.height
            picture = picture.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: (output.width / crop.width) / scale])
        }
        let bounds = CGRect(origin: .zero, size: output)
        picture = picture.cropped(to: bounds)
        picture = MediaFilters.apply(edit.adjustments, to: picture, bounds: bounds)
        if let overlay { picture = overlay.cropped(to: bounds).composited(over: picture) }
        return picture.cropped(to: bounds)
    }

    /// Upright original pixels of `size` (bottom-left origin) to the frame's: turned, flipped, then straightened and
    /// enlarged around the frame's middle.
    public static func frameTransform(_ size: CGSize, edit: MediaEdit) -> CGAffineTransform {
        var t = edit.drawingTransform(size)
        guard abs(edit.straighten) > 0.0001 else { return t }
        let frame = edit.turnedSize(size)
        let scale = MediaEdit.straightenScale(edit.straighten, frame: frame)
        let centre = CGPoint(x: frame.width / 2, y: frame.height / 2)
        t = t.concatenating(CGAffineTransform(translationX: -centre.x, y: -centre.y))
            .concatenating(CGAffineTransform(rotationAngle: CGFloat(edit.straighten)))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: centre.x, y: centre.y))
        return t
    }

    /// A photo as sent: `image` (upright) edited, its long edge at most `longEdge`, with the drawing `overlay` (made for
    /// `outputSize`) over it.
    public static func render(_ image: CGImage, edit: MediaEdit, longEdge: Int, overlay: CGImage? = nil) -> CGImage? {
        let source = CIImage(cgImage: image)
        let output = outputSize(CGSize(width: image.width, height: image.height), edit: edit, longEdge: longEdge)
        let result = pipeline(source, edit: edit, output: output, overlay: overlay.map { CIImage(cgImage: $0) })
        return context.createCGImage(result, from: CGRect(origin: .zero, size: output), format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// `image` with its long edge at most `longEdge`; a smaller one as it is.
    public static func scaled(_ image: CGImage, longEdge: Int) -> CGImage? {
        render(image, edit: .identity, longEdge: longEdge)
    }

    // MARK: Video

    public enum ExportError: Error { case noVideo, failed }

    /// The video's frames as edited, for the player's preview and for the export; nil when the picture is not changed.
    /// `overlay` is the drawing at `outputSize(_:edit:longEdge:)` with `longEdge`.
    /// `resize` makes one for a picture that only becomes smaller.
    public static func videoComposition(_ asset: AVAsset, edit: MediaEdit, longEdge: Int = 1920, overlay: CGImage? = nil, resize: Bool = false) async throws -> AVVideoComposition? {
        guard edit.changesPicture || resize else { return nil }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ExportError.noVideo }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = natural.applying(transform)
        let upright = CGSize(width: abs(shown.width), height: abs(shown.height))
        var output = outputSize(upright, edit: edit, longEdge: longEdge)
        // Video encoders take even sizes.
        output = CGSize(width: max(2, (output.width / 2).rounded() * 2), height: max(2, (output.height / 2).rounded() * 2))
        let layer = overlay.map { CIImage(cgImage: $0) }
        let frameRate = try await track.load(.nominalFrameRate)
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            var frame = request.sourceImage
            // The source frame comes upright; should a system give the stored one, its transform is applied here.
            if abs(frame.extent.width - upright.width) > 1 || abs(frame.extent.height - upright.height) > 1 {
                frame = frame.transformed(by: transform)
            }
            frame = frame.transformed(by: CGAffineTransform(translationX: -frame.extent.minX, y: -frame.extent.minY))
            request.finish(with: pipeline(frame, edit: edit, output: output, overlay: layer), context: context)
        }
        composition.renderSize = output
        if frameRate > 0 { composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(60, max(1, frameRate.rounded())))) }
        return composition
    }

    /// `asset` trimmed, silenced and drawn as `edit` says, at most `longEdge` long (nil: as it is), written to
    /// `destination` (an `.mp4` or `.mov` it replaces). Untouched frames are copied as they are; a changed or smaller
    /// picture (or a source that cannot be copied) is encoded anew, at `bitsPerSecond` when it was promised (VideoEncoder).
    /// `overlay` is drawn for that long edge. Cancelling the task stops it.
    public static func export(_ asset: AVAsset, edit: MediaEdit, overlay: CGImage? = nil, longEdge: Int? = nil, bitsPerSecond: Double? = nil, to destination: URL,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let duration = try await asset.load(.duration)
        let range: CMTimeRange
        if let trim = edit.trim {
            let start = CMTime(seconds: trim.lowerBound, preferredTimescale: 600)
            let end = CMTimeMinimum(CMTime(seconds: trim.upperBound, preferredTimescale: 600), duration)
            range = CMTimeRange(start: start, end: end)
        } else {
            range = CMTimeRange(start: .zero, duration: duration)
        }
        let composition = AVMutableComposition()
        let videos = try await asset.loadTracks(withMediaType: .video)
        guard let video = videos.first else { throw ExportError.noVideo }
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ExportError.failed }
        try videoTrack.insertTimeRange(range, of: video, at: .zero)
        videoTrack.preferredTransform = try await video.load(.preferredTransform)
        // The sound heard: a second track of the same recording (spatial sound beside stereo) is not enabled, and is not
        // mixed over the first when the video is encoded anew.
        var heard: [AVAssetTrack] = [], silentOnes: [AVAssetTrack] = []
        if !edit.muted {
            for audio in try await asset.loadTracks(withMediaType: .audio) {
                guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                guard (try? track.insertTimeRange(range, of: audio, at: .zero)) != nil else { continue }
                if (try? await audio.load(.isEnabled)) ?? true { heard.append(track) } else { silentOnes.append(track) }
            }
        }
        if heard.isEmpty { heard = Array(silentOnes.prefix(1)) }
        try? FileManager.default.removeItem(at: destination)
        let (natural, transform) = try await video.load(.naturalSize, .preferredTransform)
        let shown = natural.applying(transform)
        let sourceEdge = Int(max(abs(shown.width), abs(shown.height)).rounded())
        // A bitrate promised is kept by encoding, also when the picture stays as large as it is.
        let resize = bitsPerSecond != nil || longEdge.map { $0 < sourceEdge } ?? false
        var rate = 0.0
        for track in [video] + (edit.muted ? [] : try await asset.loadTracks(withMediaType: .audio)) { rate += Double(try await track.load(.estimatedDataRate)) }
        let frames = Double(try await video.load(.nominalFrameRate)), sourceRate = rate
        func encode(_ drawn: AVVideoComposition) async throws {
            let target = VideoEncoder.target(quality: bitsPerSecond, output: drawn.renderSize, source: sourceRate, frames: frames > 0 ? frames : 30)
            try await VideoEncoder.write(composition, composition: drawn, sound: heard, target: target, to: destination, progress: progress)
        }
        if let drawn = try await videoComposition(composition, edit: edit, longEdge: longEdge ?? 1920, overlay: overlay, resize: resize) {
            try await encode(drawn)
            return
        }
        do {
            try await run(composition, preset: AVAssetExportPresetPassthrough, to: destination)
            progress?(1)
        } catch {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: destination)
            guard let whole = try await videoComposition(composition, edit: edit, longEdge: 1920, resize: true) else { throw error }
            try await encode(whole)
        }
    }

    private static func run(_ asset: AVAsset, preset: String, to destination: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw ExportError.failed }
        let type: AVFileType = destination.pathExtension.lowercased() == "mov" ? .mov : .mp4
        session.outputFileType = session.supportedFileTypes.contains(type) ? type : session.supportedFileTypes.first
        session.outputURL = destination
        session.shouldOptimizeForNetworkUse = true
        let box = ExportBox(session)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                box.session.exportAsynchronously {
                    if box.session.status == .completed { done.resume() } else { done.resume(throwing: box.session.error ?? ExportError.failed) }
                }
            }
        } onCancel: { box.session.cancelExport() }
        try Task.checkCancellation()
    }

    /// The session crosses into its completion handler, which AVFoundation calls once.
    private final class ExportBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }
}

/// «Настройки» as Core Image filters, in the order a photo editor applies them: exposure and colour, the tone
/// curve (with fade, light and dark parts), tints, sharpness, the blur, then the vignette and the grain over all.
public enum MediaFilters {
    public static func apply(_ values: MediaAdjustments, to input: CIImage, bounds: CGRect) -> CIImage {
        guard !values.isIdentity else { return input }
        var image = input
        if abs(values.exposure) > 0.001 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: values.exposure * 1.0])
        }
        if abs(values.brightness) > 0.001 || abs(values.contrast) > 0.001 || abs(values.saturation) > 0.001 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: values.brightness * 0.18,
                kCIInputContrastKey: 1 + values.contrast * (values.contrast > 0 ? 0.45 : 0.35),
                kCIInputSaturationKey: 1 + values.saturation,
            ])
        }
        if abs(values.warmth) > 0.001 {
            // A target neutral below the source's shifts the picture towards yellow (warmer), above it towards blue.
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - CGFloat(values.warmth) * 2600, y: 0),
            ])
        }
        if values.enhance > 0.001 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": values.enhance * 0.7])
                .applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": values.enhance * 0.45, "inputHighlightAmount": 1 - values.enhance * 0.2])
        }
        let curve = MediaFilters.curve(values)
        if zip(curve, MediaAdjustments.straightCurve).contains(where: { abs($0 - $1) > 0.001 }) {
            var parameters: [String: Any] = [:]
            for (index, y) in curve.enumerated() { parameters["inputPoint\(index)"] = CIVector(x: CGFloat(index) / 4, y: CGFloat(y)) }
            image = image.applyingFilter("CIToneCurve", parameters: parameters)
        }
        if let tint = values.shadowsTint, tint.a > 0.001 { image = tinted(image, tint, shadows: true, bounds: bounds) }
        if let tint = values.highlightsTint, tint.a > 0.001 { image = tinted(image, tint, shadows: false, bounds: bounds) }
        if values.sharpen > 0.001 {
            image = image.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: values.sharpen * 0.9, kCIInputRadiusKey: 1.6])
        }
        if values.blur.mode != .off { image = blurred(image, values.blur, bounds: bounds) }
        if values.vignette > 0.001 {
            image = image.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: bounds.midX, y: bounds.midY),
                kCIInputRadiusKey: hypot(bounds.width, bounds.height) / 2 * 0.72,
                kCIInputIntensityKey: values.vignette * 0.9,
                "inputFalloff": 0.6,
            ])
        }
        if values.grain > 0.001 {
            // Grey noise around the middle, laid in soft light: the middle grey itself changes nothing.
            let amount = CGFloat(values.grain) * 0.35
            let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
                .transformed(by: CGAffineTransform(scaleX: 1.2, y: 1.2))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: 0.5 - amount / 2, y: 0.5 - amount / 2, z: 0.5 - amount / 2, w: 1),
                ]).cropped(to: bounds)
            image = noise.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        }
        return image.cropped(to: bounds)
    }

    /// The tone curve with the fade (blacks lifted, whites a little lowered) applied over it.
    public static func curve(_ values: MediaAdjustments) -> [Double] {
        let base = values.effectiveCurve
        guard values.fade > 0.001 else { return base }
        let lift = values.fade * 0.22, lower = values.fade * 0.06
        return base.map { lift + $0 * (1 - lift - lower) }
    }

    /// `tint` laid in soft light over the dark (or light) parts, by the picture's own brightness.
    private static func tinted(_ image: CIImage, _ tint: MediaColor, shadows: Bool, bounds: CGRect) -> CIImage {
        let colour = CIImage(color: CIColor(red: CGFloat(tint.r), green: CGFloat(tint.g), blue: CGFloat(tint.b))).cropped(to: bounds)
        let washed = colour.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        let weight = CGFloat(tint.a)
        // The brightness as grey, turned round for the dark parts, scaled by the strength.
        let lum = CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0)
        let sign: CGFloat = shadows ? -1 : 1
        let mask = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: lum.x * sign * weight, y: lum.y * sign * weight, z: lum.z * sign * weight, w: 0),
            "inputGVector": CIVector(x: lum.x * sign * weight, y: lum.y * sign * weight, z: lum.z * sign * weight, w: 0),
            "inputBVector": CIVector(x: lum.x * sign * weight, y: lum.y * sign * weight, z: lum.z * sign * weight, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: shadows ? weight : 0, y: shadows ? weight : 0, z: shadows ? weight : 0, w: 0),
        ])
        return washed.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask])
    }

    /// The picture blurred around a sharp circle or band (white in the mask is blurred).
    private static func blurred(_ image: CIImage, _ blur: MediaBlur, bounds: CGRect) -> CIImage {
        let side = min(bounds.width, bounds.height)
        // The blur's centre counts from the top left; Core Image's y from the bottom.
        let centre = CGPoint(x: bounds.minX + blur.center.x * bounds.width, y: bounds.maxY - blur.center.y * bounds.height)
        let inner = CGFloat(blur.size) * side, outer = inner * 1.7 + side * 0.04
        let mask: CIImage
        switch blur.mode {
        case .off: return image
        case .radial:
            mask = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(cgPoint: centre), "inputRadius0": inner, "inputRadius1": outer,
                "inputColor0": CIColor.black, "inputColor1": CIColor.white,
            ])!.outputImage!.cropped(to: bounds)
        case .linear:
            // The band runs along `angle` (clockwise on screen); its normal in Core Image's upward y.
            let normal = CGPoint(x: CGFloat(sin(blur.angle)), y: CGFloat(cos(blur.angle)))
            func side(_ sign: CGFloat) -> CIImage {
                CIFilter(name: "CILinearGradient", parameters: [
                    "inputPoint0": CIVector(x: centre.x + normal.x * inner * sign, y: centre.y + normal.y * inner * sign),
                    "inputPoint1": CIVector(x: centre.x + normal.x * outer * sign, y: centre.y + normal.y * outer * sign),
                    "inputColor0": CIColor.black, "inputColor1": CIColor.white,
                ])!.outputImage!
            }
            mask = side(1).applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: side(-1)]).cropped(to: bounds)
        }
        return image.clampedToExtent()
            .applyingFilter("CIMaskedVariableBlur", parameters: [kCIInputRadiusKey: side * 0.035 * CGFloat(blur.strength) + 1, "inputMask": mask])
            .cropped(to: bounds)
    }
}
