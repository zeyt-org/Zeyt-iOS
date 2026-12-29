import Foundation
import Network
@testable import PairxChatCore

/// The storage as the phone sees it, on this Mac: any number of objects, uploaded whole or by parts, read by ranges. Unlike the
/// buckets of the other tests it can be far away (`latency`) and give each connection only so much (`rate`).
final class MediaStand: @unchecked Sendable {
    private struct Upload { var id: String; var total: Int; var parts: [Int: Data] = [:]; var done = false }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "media-stand", attributes: .concurrent)
    private let lock = NSLock()
    private var uploads: [String: Upload] = [:], byRequest: [String: String] = [:]
    private var gets: [(object: String, range: String?)] = [], flying = 0, most = 0, events: [String] = []
    let partSize: Int, partsFrom: Int
    /// Seconds before an answer; bytes a second for each request.
    var latency = 0.0, rate: Double?
    /// Seconds more for a read that begins at such a byte.
    var held: ((Int) -> Double)?
    var port: UInt16 { listener.port!.rawValue }
    var host: String { "127.0.0.1:\(port)" }

    static func start(partSize: Int = 8 << 20, partsFrom: Int = 16 << 20) async throws -> MediaStand {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let stand = MediaStand(try NWListener(using: parameters), partSize, partsFrom)
        stand.listener.newConnectionHandler = { [weak stand] connection in
            guard let stand else { return }
            connection.start(queue: stand.queue)
            stand.serve(connection, Data())
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            stand.listener.stateUpdateHandler = { if case .ready = $0 { stand.listener.stateUpdateHandler = nil; done.resume() } }
            stand.listener.start(queue: stand.queue)
        }
        return stand
    }
    private init(_ listener: NWListener, _ partSize: Int, _ partsFrom: Int) { self.listener = listener; self.partSize = partSize; self.partsFrom = partsFrom }
    func stop() { listener.cancel() }

    /// Every read of an object.
    var reads: [(object: String, range: String?)] { lock.withLock { gets } }
    /// The most requests served at one moment since the last `resetCounts`.
    var mostAtOnce: Int { lock.withLock { most } }
    var log: [String] { lock.withLock { events } }
    func resetCounts() { lock.withLock { most = 0; gets = []; events = [] } }
    /// The ciphertext of an object.
    func object(_ id: String) -> Data? { lock.withLock { uploads[id].map { upload in upload.parts.keys.sorted().reduce(into: Data()) { $0.append(upload.parts[$1]!) } } } }
    func put(object id: String, _ data: Data) { lock.withLock { uploads[id] = Upload(id: id, total: data.count, parts: [1: data], done: true) } }
    func url(_ path: String) -> URL { URL(string: "http://\(host)/\(path)")! }

    /// The chat's operations on uploads.
    var request: EncryptedMedia.Request { { op, params in try JSONSerialization.data(withJSONObject: self.answer(op, params)) } }
    func answer(_ op: String, _ params: [String: Any]) throws -> [String: Any] {
        try lock.withLock {
            events.append(op)
            func count(_ total: Int) -> Int { (total + partSize - 1) / partSize }
            func links(_ id: String, _ numbers: [Int]) -> [[String: Any]] { numbers.map { ["number": $0, "link": ["url": url("put/\(id)/\($0)").absoluteString]] } }
            switch op {
            case "media_upload_begin":
                let asked = params["client_request_id"] as! String, total = Int(params["size"] as! String)!
                let id = byRequest[asked] ?? UUID().uuidString.lowercased()
                byRequest[asked] = id
                if uploads[id] == nil { uploads[id] = Upload(id: id, total: total) }
                if uploads[id]!.done { return ["upload_id": id, "mode": "stored"] }
                if total < partsFrom { return ["upload_id": id, "mode": "single", "single": ["url": url("put/\(id)/1").absoluteString], "expires_in": 3600] }
                return ["upload_id": id, "mode": "parts", "part_size": String(partSize), "part_count": count(total), "parts": links(id, Array(1...min(4, count(total)))), "expires_in": 3600]
            case "media_upload_status":
                let id = params["upload_id"] as! String
                return ["upload_id": id, "received": uploads[id]!.parts.map { ["number": $0.key, "size": String($0.value.count)] as [String: Any] },
                        "parts": links(id, params["numbers"] as? [Int] ?? []), "expires_in": 3600]
            default:
                let id = params["upload_id"] as! String
                guard uploads[id]!.parts.values.reduce(0, { $0 + $1.count }) == uploads[id]!.total else { throw ChatError.server(code: 409, message: "incomplete", reason: "media_incomplete") }
                uploads[id]!.done = true
                return ["object": id]
            }
        }
    }

    private func serve(_ connection: NWConnection, _ held: Data, _ began: Date? = nil) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, ended, error in
            guard let self, error == nil else { connection.cancel(); return }
            let held = held + (data ?? Data()), began = began ?? Date()
            guard let end = held.range(of: Data("\r\n\r\n".utf8)) else { if ended { connection.cancel() } else { self.serve(connection, held, began) }; return }
            let lines = String(decoding: held[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            func header(_ name: String) -> String? { lines.first { $0.lowercased().hasPrefix(name + ":") }.map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) } }
            let length = Int(header("content-length") ?? "") ?? 0
            let line = lines[0].components(separatedBy: " ")
            self.body(connection, Data(held[end.upperBound...]), length: length, began: began) { body, rest in
                self.reply(connection, method: line[0], path: line[1], range: header("range"), body: body, began: began) { self.serve(connection, rest) }
            }
            self.lock.withLock { self.flying += 1; self.most = max(self.most, self.flying); self.events.append(line[0] + " " + line[1]) }
        }
    }
    private func body(_ connection: NWConnection, _ held: Data, length: Int, began: Date, then: @escaping (Data, Data) -> Void) {
        if held.count >= length { then(Data(held.prefix(length)), Data(held.dropFirst(length))); return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, ended, error in
            guard let self, error == nil, !ended, let data else { self?.lock.withLock { self?.flying -= 1 }; connection.cancel(); return }
            self.body(connection, held + data, length: length, began: began, then: then)
        }
    }
    private func reply(_ connection: NWConnection, method: String, path: String, range: String?, body: Data, began: Date, next: @escaping () -> Void) {
        let pieces = path.split(separator: "/").map(String.init)
        var status = "200 OK", headers = "", content = Data()
        lock.withLock {
            if method == "PUT" { uploads[pieces[1]]?.parts[Int(pieces[2])!] = body; return }
            gets.append((pieces[1], range))
            guard let upload = uploads[pieces[1]] else { status = "404 Not Found"; return }
            content = upload.parts.keys.sorted().reduce(into: Data()) { $0.append(upload.parts[$1]!) }
            let bounds = (range?.dropFirst("bytes=".count).split(separator: "-") ?? []).compactMap { Int($0) }
            if let start = bounds.first {
                let end = min(content.count - 1, bounds.count > 1 ? bounds[1] : .max)
                guard start <= end else { status = "416 X"; content = Data(); return }
                headers = "Content-Range: bytes \(start)-\(end)/\(content.count)\r\n"; status = "206 Partial Content"
                content = content.subdata(in: start..<end + 1)
            }
        }
        let bytes = Double(max(body.count, content.count)), needed = latency + (rate.map { bytes / $0 } ?? 0) + (method == "GET" ? held?(range.flatMap { Int($0.dropFirst(6).prefix { $0 != "-" }) } ?? 0) ?? 0 : 0)
        queue.asyncAfter(deadline: .now() + max(0, needed - Date().timeIntervalSince(began))) {
            self.lock.withLock { self.flying -= 1 }
            connection.send(content: Data("HTTP/1.1 \(status)\r\nContent-Length: \(content.count)\r\n\(headers)\r\n".utf8) + content, completion: .contentProcessed { error in
                if error == nil { next() } else { connection.cancel() }
            })
        }
    }
}
