import CoreImage
import CoreImage.CIFilterBuiltins
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The sheet a person prints or keeps as a PDF: the recovery code as a QR for Zeyt's scanner
/// and in groups for the eyes, A4, black on white. Neither the address nor the name is on it: whoever finds it does not
/// learn whose it is. Nothing of it is written to a file here: the printer and the system's export take it from memory.
enum RecoverySheet {
    private static let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    private static let margin: CGFloat = 64

    static func pdf(code: String, date: Date = Date()) -> Data? {
        guard let text = RecoveryQR.text(for: code), let modules = modules(text) else { return nil }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: Strings.RecoveryCode.sheetTitle, kCGPDFContextCreator as String: Brand.app]
        return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
            context.beginPage()
            let width = page.width - margin * 2
            var top = margin
            func write(_ string: String, _ font: UIFont, spacing: CGFloat, centered: Bool = false, line: CGFloat = 4) {
                let style = NSMutableParagraphStyle()
                style.lineSpacing = line
                style.alignment = centered ? .center : .natural
                let words = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: UIColor.black, .paragraphStyle: style])
                let height = ceil(words.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
                words.draw(with: CGRect(x: margin, y: top, width: width, height: height), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                top += height + spacing
            }
            write(Strings.RecoveryCode.sheetTitle, .systemFont(ofSize: 26, weight: .bold), spacing: 6)
            write(Strings.RecoveryCode.sheetCreated(date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(AppLanguage.locale))),
                  .systemFont(ofSize: 13), spacing: 36)
            // 5 cm, drawn as squares: sharp on any printer.
            let side: CGFloat = 142, cell = side / CGFloat(modules.count)
            let left = (page.width - side) / 2
            UIColor.black.setFill()
            for (y, row) in modules.enumerated() {
                for (x, dark) in row.enumerated() where dark {
                    // A hair wider, so no white line shows between the squares.
                    context.cgContext.fill(CGRect(x: left + CGFloat(x) * cell, y: top + CGFloat(y) * cell, width: cell + 0.05, height: cell + 0.05))
                }
            }
            top += side + 32
            let groups = code.split(separator: "-").map(String.init)
            for start in stride(from: 0, to: groups.count, by: 4) {
                write(groups[start..<min(start + 4, groups.count)].joined(separator: "-"), .monospacedSystemFont(ofSize: 20, weight: .semibold),
                      spacing: 8, centered: true)
            }
            top += 28
            for line in [Strings.RecoveryCode.sheetHow, Strings.RecoveryCode.sheetOnlyApp, Strings.RecoveryCode.sheetWhere + ". " + Strings.RecoveryCode.limit,
                         Strings.RecoveryCode.sheetReplace] {
                write(line, .systemFont(ofSize: 14), spacing: 14)
            }
        }
    }

    /// The QR's squares, true for a dark one, with no quiet zone (the sheet is white around it). Correction Q: a worn
    /// sheet still reads.
    private static func modules(_ text: String) -> [[Bool]]? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "Q"
        guard let output = filter.outputImage else { return nil }
        let width = Int(output.extent.width), height = Int(output.extent.height)
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(output, toBitmap: &pixels, rowBytes: width * 4, bounds: output.extent, format: .RGBA8, colorSpace: nil)
        let rows = (0..<height).map { y in (0..<width).map { x in pixels[(y * width + x) * 4] < 128 } }
        let used = rows.indices.filter { rows[$0].contains(true) }, columns = (0..<width).filter { x in rows.contains { $0[x] } }
        guard let first = used.first, let last = used.last, let left = columns.first, let right = columns.last else { return nil }
        return rows[first...last].map { Array($0[left...right]) }
    }

    /// «Напечатать»: the system's printing. True once the printer took it.
    @MainActor static func print(_ pdf: Data) async -> Bool {
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.outputType = .grayscale
        info.jobName = Brand.app
        controller.printInfo = info
        controller.printingItem = pdf
        return await withCheckedContinuation { done in
            let shown = controller.present(animated: true) { controller, completed, _ in
                controller.printingItem = nil
                done.resume(returning: completed)
            }
            if !shown { done.resume(returning: false) }
        }
    }

    /// The QRs' texts in a chosen file: the saved sheet, or a picture of it. The file is read where it is, never copied.
    static func texts(in file: URL) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: file), data.count < 50_000_000 else { return [] }
            var pictures: [CIImage] = []
            if let document = PDFDocument(data: data) {
                for index in 0..<min(document.pageCount, 10) {
                    guard let page = document.page(at: index) else { continue }
                    let size = page.bounds(for: .mediaBox).size
                    if let image = CIImage(image: page.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .mediaBox)) { pictures.append(image) }
                }
            } else if let image = CIImage(data: data) {
                pictures.append(image)
            }
            let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            return pictures.flatMap { detector?.features(in: $0) ?? [] }.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        }.value
    }
}

/// The sheet for «Сохранить PDF в Файлы»: handed to the system's export from memory.
struct RecoverySheetFile: FileDocument {
    static let readableContentTypes = [UTType.pdf]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

extension View {
    /// Opens the saved sheet from «Файлы» (a PDF, or a picture of it) and offers its codes to `take`, as the camera does.
    /// `say`: the file has none.
    func recoverySheetPicker(_ shown: Binding<Bool>, take: @escaping (String) -> Bool, say: @escaping (String) -> Void) -> some View {
        fileImporter(isPresented: shown, allowedContentTypes: [.pdf, .image]) { result in
            guard case .success(let file) = result else { return }
            Task { @MainActor in
                let texts = await RecoverySheet.texts(in: file)
                if texts.isEmpty { say(Strings.RecoveryCode.noQrInFile); return }
                // Nothing after the first one taken; each refusal says why itself.
                for text in texts where take(String(text.prefix(1024))) { return }
            }
        }
    }
}
