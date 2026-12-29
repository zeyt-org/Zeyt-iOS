import Foundation

/// The demonstration is in English whatever language the app speaks: its chats, people, files and communities are written
/// once, so the App Store's screenshots and App Review see the same content. Nothing in it names a real person, a show, a
/// brand or a university.
public enum DemoText {
    /// The demonstration's own person.
    public static var selfName: String { "Daniel" }
}

/// The photos of the demonstration: files the app bundles in `PairxDemo`; a build without them
/// (the Swift package's tests) shows the tiny placeholder instead.
public enum DemoPhoto: String, CaseIterable, Sendable {
    case lake, river, valley, city, pizza, desk, concert

    public var id: String {
        let index = Self.allCases.firstIndex(of: self) ?? 0
        return String(format: "00000000-0000-4000-8000-0000000009%02d", 10 + index)
    }
    /// The file's size, as `photos/` keeps it (1080 px wide or 1440 px tall).
    public var size: (width: Int, height: Int) {
        switch self {
        case .city: return (1080, 1350)
        case .valley, .concert: return (1080, 1440)
        case .lake, .river, .pizza, .desk: return (960, 1440)
        }
    }
    public var metadata: AttachmentMetadata { AttachmentMetadata(width: size.width, height: size.height) }
    public var data: Data? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("PairxDemo/\(rawValue).jpg") else { return nil }
        return try? Data(contentsOf: url)
    }
}

/// The demonstration's document: a one-page PDF written here, so the demo has a file to download and open without
/// carrying anyone's document (the reader opens it from the concert chat).
public enum DemoFile {
    public static let id = "00000000-0000-4000-8000-000000000930"
    /// The same in every language: the document itself is in English.
    public static let name = "Line-up.pdf"
    /// A valid PDF 1.4 with a few lines in Helvetica (Latin only: the standard fonts have no Cyrillic).
    public static let pdf: Data = {
        let lines = ["Friday concert", "", "19:00  Doors open", "19:30  Opening act", "20:30  Main set", "22:00  Encore", "", "Door code 4815"]
        var content = "BT /F1 28 Tf 72 740 Td (\(lines[0])) Tj ET\n"
        for (index, line) in lines.dropFirst().enumerated() where !line.isEmpty {
            content += "BT /F1 16 Tf 72 \(700 - index * 26) Td (\(line)) Tj ET\n"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d 00000 n \n", offset) }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(text.utf8)
    }()
}

/// The demonstration's video: five seconds made from the concert photo, bundled in `PairxDemo`.
/// A build without the file (the Swift package's tests) leaves it out of the chat.
public enum DemoClip {
    public static let id = "00000000-0000-4000-8000-000000000931"
    public static let name = "Encore.mp4"
    public static let metadata = AttachmentMetadata(width: 540, height: 720, duration: 5)
    public static var data: Data? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("PairxDemo/encore.mp4") else { return nil }
        return try? Data(contentsOf: url)
    }
}
