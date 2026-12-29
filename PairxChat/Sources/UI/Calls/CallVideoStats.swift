#if canImport(LiveKit)
import Foundation
import LiveKit
import os
import VideoToolbox

/// The call's video measured, before any codec or bitrate is changed: which codec the phones actually agreed on, whether
/// the hardware encodes and decodes it, what picture goes out and comes in, and what holds it back — the network or the processor.
/// Every 5 s a line and, when the room closes, a summary of the whole call, to the system log (Console.app: subsystem of the app,
/// category `CallVideo`) at the notice level, which the iPhone keeps: `sudo log collect --device` on a Mac takes it off the phone after
/// the calls (info lines were neither kept nor shown live). No identities, keys or content go in. `CallVideoStats.kt` writes the same on Android.
@MainActor final class CallVideoStats {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Zeyt", category: "CallVideo")

    /// The one lower simulcast layer under the 720p camera: 360p at 30 fps. LiveKit's own were 180p at 15 fps and 360p at 20, and a
    /// burst of loss on the iPhone's Wi-Fi left it on 320×180 for the rest of the call. Two layers send about what the
    /// three did (~0.5 + 1.7 Mbit/s); on a link under ~0.5 Mbit/s the picture now stalls instead of going to 180p.
    /// `CallVideoStats.kt` keeps the same on Android.
    nonisolated static let fallbackLayers = [VideoParameters(dimensions: .h360_169, encoding: VideoEncoding(maxBitrate: 500_000, maxFps: 30))]

    /// The camera's height in calls: 1080p, coded as H.265 in hardware (at ~2 Mbit/s it costs little more than
    /// 720p did on H.264). `CallVideoStats.kt` keeps the same on Android; the Mac lets its own setting choose.
    nonisolated static let cameraHeight = 1080

    /// The middle layer under a 1080p camera: without it a slightly worse link fell from 1080p straight to 360p.
    nonisolated static let layer720 = VideoParameters(dimensions: .h720_169, encoding: VideoEncoding(maxBitrate: 1_200_000, maxFps: 30))

    /// The top layer's ceiling on H.265, by the camera's height: about two thirds of what LiveKit's presets give H.264 (3, 1.7, 0.45 Mbit/s),
    /// for the same picture; the lower layers come from `cameraLayers`.
    nonisolated static func cameraEncoding(height: Int) -> VideoEncoding {
        VideoEncoding(maxBitrate: height >= 900 ? 2_000_000 : height >= 480 ? 1_200_000 : 500_000, maxFps: 30)
    }

    /// The lower simulcast layers under a camera of this height: 720p and 360p under 1080p, 360p under 720p, none under 360p.
    nonisolated static func cameraLayers(height: Int) -> [VideoParameters] {
        height >= 900 ? fallbackLayers + [layer720] : height >= 480 ? fallbackLayers : []
    }

    /// This device decodes H.265 in hardware: it says so to the room (`video.h265`).
    nonisolated static let decodesH265 = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)

    /// The camera's own publish options: H.265, coded in hardware on the iPhone and the Mac and about a third lighter than H.264 for the
    /// same picture, while everyone in the room shows it (`h265`); else H.264, also in hardware, at the
    /// same ceiling (near 2 Mbit/s, not H.264's 3). No backup codec: LiveKit sends it without frame encryption, and Windows saw no
    /// camera. A shown screen keeps the room's H.264: its viewers are often on Windows.
    static func cameraOptions(height: Int = cameraHeight, h265: Bool = true) -> VideoPublishOptions {
        VideoPublishOptions(encoding: cameraEncoding(height: height), simulcastLayers: cameraLayers(height: height),
                            preferredCodec: h265 ? .h265 : .h264)
    }

    /// Turns the camera on with `cameraOptions`; a server or device that refuses H.265 gets the room's H.264 instead of no camera.
    /// The options count only for the first publish: later the track is only muted and unmuted, until `switchCodec` takes it out.
    static func setCamera(_ on: Bool, in room: Room, height: Int = cameraHeight, h265: Bool = true) async {
        let id = ObjectIdentifier(room)
        let previous = publishing[id]
        let task = Task { @MainActor in
            // One change of the camera at a time: a codec switch on its way first.
            await previous?.value
            do { try await room.localParticipant.setCamera(enabled: on, publishOptions: cameraOptions(height: height, h265: h265)) } catch {
                // A room closed meanwhile is no reason to publish again: that publish would land on a closed connection.
                guard on, case .connected = room.connectionState else { return }
                log.notice("камера без H.265: \(String(describing: error), privacy: .public)")
                _ = try? await room.localParticipant.setCamera(enabled: true)
            }
        }
        publishing[id] = task
        await task.value
        if publishing[id] == task { publishing[id] = nil }
    }

    /// the camera in the room goes out again on the codec the room now allows, the same camera and side.
    /// LiveKit cannot change the codec of a published track. A camera turned off is only taken out: the next `setCamera` publishes it
    /// on the new codec. Already on it (no hardware H.265 encoder, so H.264 either way) — nothing changes.
    static func switchCodec(h265: Bool, in room: Room, height: Int = cameraHeight, cameraOn: @escaping @MainActor () -> Bool) async {
        let id = ObjectIdentifier(room)
        let previous = publishing[id]
        let task = Task { @MainActor in
            await previous?.value
            guard case .connected = room.connectionState,
                  let publication = room.localParticipant.firstCameraPublication as? LocalTrackPublication else { return }
            let wanted = h265 ? "h265" : "h264"
            guard !publication.mimeType.lowercased().hasSuffix(wanted) else { return }
            let capture = ((publication.track as? LocalVideoTrack)?.capturer as? CameraCapturer)?.options
            log.notice("камера снова в комнате на \(wanted, privacy: .public)")
            do { try await room.localParticipant.unpublish(publication: publication) } catch {
                log.notice("камера не вышла из комнаты: \(String(describing: error), privacy: .public)")
                return
            }
            guard cameraOn(), case .connected = room.connectionState else { return }
            do {
                try await room.localParticipant.setCamera(enabled: true, captureOptions: capture, publishOptions: cameraOptions(height: height, h265: h265))
            } catch {
                guard case .connected = room.connectionState else { return }
                log.notice("камера без H.265: \(String(describing: error), privacy: .public)")
                _ = try? await room.localParticipant.setCamera(enabled: true, captureOptions: capture)
            }
        }
        publishing[id] = task
        await task.value
        if publishing[id] == task { publishing[id] = nil }
    }

    /// Camera publishes still on their way, by room ([close]).
    private static var publishing: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// Leaves `room` once a camera publish on its way has finished (at most 10 s). The camera takes seconds to start; a call
    /// ended within them closed the room under the publish, and WebRTC crashed adding the camera to the closed connection
    /// (Mac, a call ended after one second). Shared by the iPhone and the Mac.
    static func close(_ room: Room) async {
        if let pending = publishing.removeValue(forKey: ObjectIdentifier(room)) {
            log.notice("выход из комнаты ждёт камеру")
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await pending.value }
                group.addTask { try? await Task.sleep(nanoseconds: 10_000_000_000) }
                await group.next()
                group.cancelAll()
            }
        }
        await room.disconnect()
    }

    /// The cumulative counters of one RTP stream at the last sample: the next one turns them into rates.
    private struct Counter { var time: Double; var bytes: UInt64; var qp: UInt64; var frames: UInt }
    /// One direction over the whole call.
    fileprivate struct Totals {
        var samples = 0, kbps = 0.0, fps = 0.0, height = 0.0
        var qp = 0.0, qpSamples = 0
        var network = 0, processor = 0
        var lowest: UInt?
        var codecs: Set<String> = []
    }

    private var last: [String: Counter] = [:]
    private var sent = Totals()
    private var received = Totals()
    /// Whether this room's first sample said so: proof in the log that the measurement ran, even with nothing to measure.
    private var started = false

    /// What the room's video is doing now: the camera or screen I send, every picture I receive, and the network path.
    func sample(_ room: Room) {
        var lines: [String] = []
        var network: TrackStatistics?
        var tracks = 0, measured = 0
        for publication in room.localParticipant.localVideoTracks {
            guard let track = publication.track as? LocalVideoTrack else { continue }
            tracks += 1
            guard let statistics = track.statistics else { continue }
            measured += 1
            network = network ?? statistics
            if let line = outgoing(statistics, source: publication.source == .screenShareVideo ? "экран" : "камера") { lines.append(line) }
        }
        var index = 0
        for participant in room.remoteParticipants.values {
            for publication in participant.videoTracks {
                guard let track = publication.track as? RemoteVideoTrack else { continue }
                tracks += 1
                guard let statistics = track.statistics else { continue }
                measured += 1
                index += 1
                network = network ?? statistics
                if let line = incoming(statistics, label: publication.source == .screenShareVideo ? "экран \(index)" : "видео \(index)") { lines.append(line) }
            }
        }
        if !started {
            started = true
            Self.log.notice("замер видео начат")
        }
        // Nothing to say: why, so that an empty log is never a mystery again.
        guard !lines.isEmpty else {
            Self.log.notice("нет строк: видеотреков \(tracks), со статистикой \(measured)")
            return
        }
        if let pair = network?.iceCandidatePair.first(where: { $0.nominated == true }) ?? network?.iceCandidatePair.first {
            var parts: [String] = []
            if let rtt = pair.currentRoundTripTime { parts.append("RTT \(Int(rtt * 1000)) мс") }
            if let up = pair.availableOutgoingBitrate { parts.append("канал ↑ \(Int(up / 1000)) кбит/с") }
            if let down = pair.availableIncomingBitrate { parts.append("канал ↓ \(Int(down / 1000)) кбит/с") }
            if !parts.isEmpty { lines.append("сеть: " + parts.joined(separator: " · ")) }
        }
        for line in lines { Self.log.notice("\(line, privacy: .public)") }
    }

    /// The whole call in two lines; the counters start over for the next room.
    func finish() {
        for (arrow, totals) in [("↑", sent), ("↓", received)] where totals.samples > 0 {
            Self.log.notice("\(Self.summary(arrow, totals), privacy: .public)")
        }
        if started && sent.samples + received.samples == 0 { Self.log.notice("итог: ни одного замера с видео") }
        last = [:]; sent = Totals(); received = Totals(); started = false
    }

    private func outgoing(_ statistics: TrackStatistics, source: String) -> String? {
        let layers = statistics.outboundRtpStream.filter { $0.kind == "video" && $0.active != false }
        guard !layers.isEmpty else { return nil }
        var kbps = 0.0
        for layer in layers { kbps += rate(layer.id, time: layer.timestamp, bytes: layer.bytesSent, qp: nil, frames: nil).kbps }
        // The best layer is the picture the other side sees when its network allows.
        guard let top = layers.max(by: { ($0.frameHeight ?? 0) < ($1.frameHeight ?? 0) }) else { return nil }
        let qp = rate(top.id + "#qp", time: top.timestamp, bytes: 0, qp: top.qpSum, frames: top.framesEncoded).qp
        let codec = Self.codec(statistics, top.codecId)
        let coder = Self.coder(top.encoderImplementation, hardware: top.powerEfficientEncoder)
        let limit = top.qualityLimitationReason
        var parts = ["↑ \(source) \(codec)", coder, Self.picture(top.frameWidth, top.frameHeight, top.framesPerSecond)]
        // Sent and aimed at over all the layers, so that the two numbers measure the same thing.
        let target = layers.compactMap(\.targetBitrate).reduce(0, +)
        parts.append(target > 0 ? "\(Int(kbps)) из \(Int(target / 1000)) кбит/с" : "\(Int(kbps)) кбит/с")
        if let qp { parts.append("QP \(Int(qp))") }
        if let limit, limit != .none { parts.append("упор: \(limit == .bandwidth ? "сеть" : limit == .cpu ? "процессор" : "другое")") }
        if layers.count > 1 { parts.append("слоёв \(layers.count)") }
        if let mode = top.scalabilityMode { parts.append(mode) }
        sent.add(kbps: kbps, fps: top.framesPerSecond, height: top.frameHeight, qp: qp, codec: "\(codec) \(coder)",
                 network: limit == .bandwidth, processor: limit == .cpu)
        return parts.joined(separator: " · ")
    }

    private func incoming(_ statistics: TrackStatistics, label: String) -> String? {
        guard let stream = statistics.inboundRtpStream.first(where: { $0.kind == "video" }) else { return nil }
        let measured = rate(stream.id, time: stream.timestamp, bytes: stream.bytesReceived, qp: stream.qpSum, frames: stream.framesDecoded)
        let codec = Self.codec(statistics, stream.codecId)
        let coder = Self.coder(stream.decoderImplementation, hardware: stream.powerEfficientDecoder)
        var parts = ["↓ \(label) \(codec)", coder, Self.picture(stream.frameWidth, stream.frameHeight, stream.framesPerSecond), "\(Int(measured.kbps)) кбит/с"]
        if let qp = measured.qp { parts.append("QP \(Int(qp))") }
        if let lost = stream.packetsLost, let got = stream.packetsReceived, lost + Int64(got) > 0 {
            parts.append(String(format: "потери %.1f%%", Double(lost) * 100 / Double(lost + Int64(got))))
        }
        if let freezes = stream.freezeCount { parts.append("фризы \(freezes) (" + String(format: "%.1f с", stream.totalFreezesDuration ?? 0) + ")") }
        received.add(kbps: measured.kbps, fps: stream.framesPerSecond, height: stream.frameHeight, qp: measured.qp, codec: "\(codec) \(coder)",
                     network: false, processor: false)
        return parts.joined(separator: " · ")
    }

    /// Rates since the last sample of the same stream: kbit/s, and the average quantiser of the frames coded meanwhile (lower is a
    /// sharper picture; the scales differ: H.264 0–51, blocky above ~35; VP8 0–127.
    private func rate(_ id: String, time: Double, bytes: UInt64?, qp: UInt64?, frames: UInt?) -> (kbps: Double, qp: Double?) {
        let now = Counter(time: time, bytes: bytes ?? 0, qp: qp ?? 0, frames: frames ?? 0)
        defer { last[id] = now }
        guard let before = last[id], now.time > before.time else { return (0, nil) }
        // WebRTC's timestamps are in microseconds.
        let seconds = (now.time - before.time) / 1_000_000
        let kbps = now.bytes >= before.bytes ? Double(now.bytes - before.bytes) * 8 / seconds / 1000 : 0
        let coded = now.frames >= before.frames ? now.frames - before.frames : 0
        let quantiser = qp != nil && coded > 0 && now.qp >= before.qp ? Double(now.qp - before.qp) / Double(coded) : nil
        return (kbps, quantiser)
    }

    private static func codec(_ statistics: TrackStatistics, _ id: String?) -> String {
        let mime = statistics.codec.first { $0.id == id }?.mimeType
        return mime.map { $0.replacingOccurrences(of: "video/", with: "") } ?? "?"
    }

    /// Who codes the frames: VideoToolbox or MediaCodec is the hardware, libvpx/libaom/OpenH264 the processor.
    private static func coder(_ name: String?, hardware: Bool?) -> String {
        let kind = hardware.map { $0 ? "аппаратный" : "программный" }
        return "[\(name ?? "?")\(kind.map { ", \($0)" } ?? "")]"
    }

    private static func picture(_ width: UInt?, _ height: UInt?, _ fps: Double?) -> String {
        let size = width.flatMap { w in height.map { "\(w)×\($0)" } } ?? "?"
        return fps.map { "\(size) \(Int($0.rounded())) к/с" } ?? size
    }

    private static func summary(_ arrow: String, _ totals: Totals) -> String {
        let n = Double(totals.samples)
        var parts = ["итог \(arrow): \(totals.codecs.sorted().joined(separator: ", "))",
                     "в среднем \(Int(totals.kbps / n)) кбит/с, \(Int(totals.height / n))p, \(Int((totals.fps / n).rounded())) к/с"]
        if totals.qpSamples > 0 { parts.append("QP \(Int(totals.qp / Double(totals.qpSamples)))") }
        if let lowest = totals.lowest { parts.append("минимум \(lowest)p") }
        if arrow == "↑" {
            parts.append("упор в сеть \(Int(Double(totals.network) * 100 / n))% времени, в процессор \(Int(Double(totals.processor) * 100 / n))%")
        }
        parts.append("замеров \(totals.samples)")
        return parts.joined(separator: " · ")
    }
}

private extension CallVideoStats.Totals {
    mutating func add(kbps: Double, fps: Double?, height: UInt?, qp: Double?, codec: String, network: Bool, processor: Bool) {
        // The first sample of a stream has no rate yet: it only primes the counters.
        guard kbps > 0 else { return }
        samples += 1
        self.kbps += kbps
        self.fps += fps ?? 0
        self.height += Double(height ?? 0)
        if let qp { self.qp += qp; qpSamples += 1 }
        if network { self.network += 1 }
        if processor { self.processor += 1 }
        if let height { lowest = min(lowest ?? height, height) }
        codecs.insert(codec)
    }
}
#endif
