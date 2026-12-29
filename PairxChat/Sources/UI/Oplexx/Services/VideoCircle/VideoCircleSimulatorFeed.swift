#if targetEnvironment(simulator)
import AVFoundation
import UIKit

/// The iOS Simulator has no camera. A moving test picture stands in for it, so recording, sending and playback
/// of round video messages can be exercised there; the «back camera» shows other colours and a square instead of
/// the ball, so a change of camera can be seen in the recording. Never compiled for a device.
final class VideoCircleSimulatorFeed {
    /// The upright picture of the latest frame, for the preview circle. Main queue.
    var onFrame: ((CGImage) -> Void)?
    /// The camera the picture stands for.
    var position: () -> AVCaptureDevice.Position = { .front }
    private let queue = DispatchQueue(label: "VideoCircleSimulatorFeed")
    private var timer: DispatchSourceTimer?
    private static let side = 480

    func start(output: VideoCircleOutput) {
        stop()
        let started = CACurrentMediaTime()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(33))
        source.setEventHandler { [weak self, weak output] in
            guard let self, let output, let buffer = self.frame(at: CACurrentMediaTime() - started, back: self.position() == .back) else { return }
            var format: CMFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            guard let format else { return }
            CMSampleBufferCreateForImageBuffer(allocator: nil, imageBuffer: buffer, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
                                               formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
            if let sample { output.ingestSimulated(sample) }
        }
        timer = source
        source.resume()
    }

    func stop() { timer?.cancel(); timer = nil }

    /// A hue that drifts, a sweeping hand and a bouncing ball: enough motion to see frames, seeks and loops.
    private func frame(at time: TimeInterval, back: Bool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferCGBitmapContextCompatibilityKey as String: true]
        CVPixelBufferCreate(nil, Self.side, Self.side, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Self.side, height: Self.side, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let side = CGFloat(Self.side), hue = CGFloat((time / 12 + (back ? 0.5 : 0)).truncatingRemainder(dividingBy: 1))
        let colors = [UIColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).cgColor, UIColor(hue: (hue + 0.25).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.45, alpha: 1).cgColor]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
        }
        let centre = CGPoint(x: side / 2, y: side / 2), angle = CGFloat(time) * 1.4
        context.setStrokeColor(UIColor(white: 1, alpha: 0.9).cgColor); context.setLineWidth(10); context.setLineCap(.round)
        context.move(to: centre); context.addLine(to: CGPoint(x: centre.x + cos(angle) * side * 0.32, y: centre.y + sin(angle) * side * 0.32)); context.strokePath()
        context.setFillColor(UIColor(white: 1, alpha: 0.95).cgColor)
        let bounce = abs(sin(time * 2.2))
        let mark = CGRect(x: side * 0.5 - 28 + cos(time * 0.9) * side * 0.22, y: side * 0.2 + bounce * side * 0.5, width: 56, height: 56)
        if back { context.fill(mark) } else { context.fillEllipse(in: mark) }
        if let image = context.makeImage() { DispatchQueue.main.async { [weak self] in self?.onFrame?(image) } }
        return buffer
    }
}
#endif
