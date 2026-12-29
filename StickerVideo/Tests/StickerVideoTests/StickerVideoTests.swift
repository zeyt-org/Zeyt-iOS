import CoreGraphics
import XCTest
@testable import StickerVideo

final class StickerVideoTests: XCTestCase {
    /// 64×64, 10 fps, half a second, VP9 with alpha as pairx-stickers writes it: red, the left half opaque, the right clear.
    /// Made with: ffmpeg -f lavfi -i "color=c=red:s=64x64:r=10:d=0.5,format=yuva420p,geq=lum='lum(X,Y)':cb='cb(X,Y)':cr='cr(X,Y)':a='if(lt(X,32),255,0)'"
    /// -c:v libvpx-vp9 -pix_fmt yuva420p -auto-alt-ref 0 -crf 30 -b:v 0 -f webm
    static let halfRed = Data(base64Encoded: "GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwEAAAAAAAL4EU2bdLpNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIHWTbuMU6uEElTDZ1OsggEnTbuMU6uEHFO7a1OsggLi7AEAAAAAAABZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmsCrXsYMPQkBNgIxMYXZmNjIuMy4xMDBXQYxMYXZmNjIuMy4xMDBEiYhAf0AAAAAAABZUrmvMrgEAAAAAAABD14EBc8WIzdG1t8/z0fGcgQAitZyDdW5kiIEAhoVWX1ZQOYOBASPjg4QF9eEA4JSwgUC6gUCagQJTwIEBVbCEVbmBARJUw2dAf3Nzn2PAgGfImUWjh0VOQ09ERVJEh4xMYXZmNjIuMy4xMDBzc9pjwItjxYjN0bW3z/PR8WfIpUWjh0VOQ09ERVJEh5hMYXZjNjIuMTEuMTAwIGxpYnZweC12cDlnyKFFo4hEVVJBVElPTkSHkzAwOjAwOjAwLjUwMDAwMDAwMAAfQ7Z1QTDngQCg36GvgQAAAIJJg0IAA/AD9gA4JBwYPgAAMGAAAGc///6UTP////9efP/////agEOomAB1oaumqe6BAaWkgkmDQgAD8AP2ADgkHBg+AAAwYAAAKKf//6/YbH//+v0N4AAAoLGhk4EAZACGAECSnABPAAADIAAAVHB1oZamlO6BAaWPhgBAkpwATwAAAyAAAFRw+4GcoLGhk4EAyACGAECSnABNoAADIAAAVHB1oZamlO6BAaWPhgBAkpwATaAAAyAAAFRw+4GcoLGhk4EBLACGAECSnABPAAADIAAAVHB1oZamlO6BAaWPhgBAkpwATwAAAyAAAFRw+4GcoLGhk4EBkACGAECSnABMQAADIAAAVHB1oZamlO6BAaWPhgBAkpwATEAAAyAAAFRw+4GcHFO7a5G7j7OBALeK94EB8YIBrPCBAw==")!

    func testAWebMIsReadAsItsFramesWithAlpha() throws {
        let clip = try WebMClip(Self.halfRed)
        XCTAssertEqual(clip.width, 64)
        XCTAssertEqual(clip.height, 64)
        XCTAssertEqual(clip.frames.count, 5)
        XCTAssertEqual(clip.frames.map(\.time), [0, 100, 200, 300, 400])
        XCTAssertTrue(clip.frames[0].key)
        XCTAssertTrue(clip.frames.allSatisfy { $0.alpha != nil })
        XCTAssertEqual(clip.duration, 500)
        XCTAssertEqual(clip.length(of: 4), 100)
    }

    func testWhatIsNoStickerIsRefused() {
        XCTAssertThrowsError(try WebMClip(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))) { XCTAssertEqual($0 as? WebMClip.Failure, .notWebM) }
        XCTAssertThrowsError(try WebMClip(Self.halfRed.prefix(300)))
        XCTAssertThrowsError(try WebMClip(Data()))
    }

    func testFramesDecodeWithTheirAlphaAndLoop() throws {
        let decoder = try StickerClipDecoder(clip: WebMClip(Self.halfRed))
        var seen: [Int] = []
        for _ in 0..<7 {
            let (image, index, length) = try decoder.next()
            seen.append(index)
            XCTAssertEqual(length, 100)
            XCTAssertEqual(image.width, 64)
            XCTAssertEqual(image.alphaInfo, .premultipliedFirst)
            let left = pixel(image, 8, 32), right = pixel(image, 56, 32)
            XCTAssertGreaterThan(left.a, 250)
            XCTAssertGreaterThan(left.r, 200)
            XCTAssertLessThan(left.g, 60)
            XCTAssertLessThan(right.a, 5)
            XCTAssertLessThan(right.r, 5, "premultiplied: a clear pixel has no colour")
        }
        XCTAssertEqual(seen, [0, 1, 2, 3, 4, 0, 1], "after the last frame, the first again")
    }

    /// A pixel drawn into a plain RGBA context.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let at = (y * image.width + x) * 4
        return (bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3])
    }
}

final class StickerVideoSpeedTests: XCTestCase {
    /// A real sticker's decoding time, when PAIRX_STICKER_WEBM names one (`swift test -c release`); skipped otherwise.
    func testASecondOfStickerDecodesQuickly() throws {
        guard let path = ProcessInfo.processInfo.environment["PAIRX_STICKER_WEBM"] else { throw XCTSkip("PAIRX_STICKER_WEBM not set") }
        let clip = try WebMClip(Data(contentsOf: URL(fileURLWithPath: path)))
        let decoder = try StickerClipDecoder(clip: clip)
        let start = Date()
        for _ in 0..<clip.frames.count { _ = try decoder.next() }
        let each = Date().timeIntervalSince(start) / Double(clip.frames.count) * 1000
        print("sticker \(clip.width)×\(clip.height), \(clip.frames.count) frames: \(String(format: "%.2f", each)) ms a frame")
    }
}

final class StickerVideoMemoryTests: XCTestCase {
    private func resident() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        return Int(info.resident_size)
    }

    /// What one playing sticker costs, when PAIRX_STICKER_WEBM names a 512 px one; skipped otherwise.
    func testWhatAPlayingStickerHolds() throws {
        guard let path = ProcessInfo.processInfo.environment["PAIRX_STICKER_WEBM"] else { throw XCTSkip("PAIRX_STICKER_WEBM not set") }
        let clip = try WebMClip(Data(contentsOf: URL(fileURLWithPath: path)))
        let before = resident()
        var decoders: [StickerClipDecoder] = []
        for _ in 0..<12 {
            let decoder = try StickerClipDecoder(clip: clip)
            for _ in 0..<10 { _ = try decoder.next() }
            decoders.append(decoder)
        }
        print("12 playing stickers: \((resident() - before) / 1_048_576) MB")
    }
}
