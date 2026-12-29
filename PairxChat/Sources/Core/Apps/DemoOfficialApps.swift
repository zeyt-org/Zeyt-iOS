import Foundation

/// Pairx's official apps in the demonstration, as the repository has them: the app's build script (project.yml,
/// «Copy maps, legal documents, brand and emoji») copies each app the server's code names, with an index,
/// into the bundle's `PairxOfficial/`. App Review opens the real apps, with all their files, and no server. The twin of
/// `DemoOfficialApps.kt`.
public enum DemoOfficialApps {
    /// One app: its fixed id and short name, its category, its manifest and its files by path.
    public struct Package: Sendable {
        public let id: String
        public let slug: String
        public let category: String
        public let manifest: AppManifest
        public let files: [(path: String, data: Data)]
    }

    /// The apps of this build; none when it bundled none (`swift test`).
    public static let packages: [Package] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("PairxOfficial", isDirectory: true) else { return [] }
        return load { path in try? Data(contentsOf: root.appendingPathComponent(path)) }
    }()

    /// The apps an index names; `read(path)` gives a file under the bundle's root. An app whose files, manifest or entry
    /// page are missing is left out, so one broken folder does not take the others.
    public static func load(_ read: (String) -> Data?) -> [Package] {
        guard let data = read("index.json"), let index = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = index["apps"] as? [[String: Any]] else { return [] }
        return apps.compactMap { app -> Package? in
            guard let dir = app["dir"] as? String, !dir.isEmpty, let id = app["id"] as? String, AppsHash.isSegment(id),
                  let slug = app["slug"] as? String, AppsHash.isSegment(slug), let paths = app["files"] as? [String] else { return nil }
            var files: [(path: String, data: Data)] = []
            for path in paths {
                guard let data = read("\(dir)/\(path)") else { return nil }
                files.append((path, data))
            }
            guard let raw = files.first(where: { $0.path == "pairx.app.json" })?.data,
                  var manifest = try? JSONDecoder().decode(AppManifest.self, from: raw),
                  !manifest.name.isEmpty, files.contains(where: { $0.path == manifest.entry }) else { return nil }
            // The name and line in English, from the manifest's `locales`: the demonstration is English whatever the
            // app speaks (DemoText).
            if let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any], let locales = json["locales"] as? [String: Any],
               let own = locales["en"] as? [String: Any] {
                if let name = own["name"] as? String, !name.isEmpty { manifest.name = name }
                if let about = own["description"] as? String, !about.isEmpty { manifest.description = about }
            }
            return Package(id: id, slug: slug, category: (app["category"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "other",
                           manifest: manifest, files: files)
        }
    }

    /// The type a file is served with, as the sandbox serves it (PairxApps' AppBundle).
    static func mimeType(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html"
        case "js", "mjs": return "text/javascript"
        case "css": return "text/css"
        case "json": return "application/json"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "woff2": return "font/woff2"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "wasm": return "application/wasm"
        default: return "application/octet-stream"
        }
    }
}
