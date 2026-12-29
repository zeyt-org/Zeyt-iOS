import XCTest
@testable import PairxChatCore

/// What «Автозагрузка» shows and what its switches leave in the person's choices.
final class MediaRuleFormTests: XCTestCase {
    private let megabyte: Int64 = 1 << 20
    private func made(_ network: MediaNetwork = .wifi, _ choice: MediaChoices.Network = .init()) -> MediaRuleForm {
        MediaRuleForm(offered: MediaRules.builtIn[network], choice: choice)
    }

    func testItShowsWhatIsOffered() {
        let wifi = made()
        XCTAssertTrue(wifi.automatic); XCTAssertTrue(wifi.photos); XCTAssertTrue(wifi.videos); XCTAssertFalse(wifi.files)
        XCTAssertEqual(wifi.videoMax, 20 * megabyte)
        XCTAssertFalse(wifi.isChanged)
        XCTAssertFalse(made(.mobile).videos)
    }

    func testOnlyWhatWasChangedIsKept() {
        var form = made()
        form.videoMax = 50 * megabyte
        XCTAssertEqual(form.choice, .init(videoMax: 50 * megabyte))
        XCTAssertTrue(form.isChanged)
        form.photos = false
        XCTAssertEqual(form.choice, .init(photos: false, videoMax: 50 * megabyte))
        form.photos = true
        form.videoMax = 20 * megabyte
        XCTAssertFalse(form.isChanged, "put back by hand, it follows the server again")
    }

    func testAKindSwitchedOffAndOn() {
        var wifi = made()
        wifi.videos = false
        XCTAssertEqual(wifi.choice, .init(videoMax: 0)); XCTAssertFalse(wifi.videos)
        wifi.videos = true
        XCTAssertFalse(wifi.isChanged)
        wifi.files = true
        XCTAssertEqual(wifi.choice, .init(fileMax: 20 * megabyte), "the server gives files no size: it begins with the usual one")
        wifi.fileMax = 5 * megabyte
        wifi.files = true
        XCTAssertEqual(wifi.fileMax, 5 * megabyte, "already on, it keeps its size")
    }

    func testOffKeepsTheChoicesAndResetForgetsThem() {
        var form = made()
        form.fileMax = 5 * megabyte
        form.automatic = false
        XCTAssertEqual(form.choice, .init(off: true, fileMax: 5 * megabyte))
        form.automatic = true
        XCTAssertEqual(form.choice, .init(fileMax: 5 * megabyte))
        form.reset()
        XCTAssertEqual(form, made())
    }

    func testTheSizesOffered() {
        XCTAssertEqual(MediaRuleForm.sizes(with: 20 * megabyte), [5, 20, 50, 100].map { $0 * megabyte })
        XCTAssertEqual(MediaRuleForm.sizes(with: 30 * megabyte), [5, 20, 30, 50, 100].map { $0 * megabyte }, "the server's own is there to be seen")
        XCTAssertEqual(MediaRuleForm.sizes(with: 0).count, 4)
    }

    func testTheSummarySaysWhatComes() {
        let size = { (bytes: Int64) in "\(bytes >> 20)" }
        XCTAssertEqual(made().summary(size), Strings.Autoload.sumPhotosVideos("20"))
        XCTAssertEqual(made(.mobile).summary(size), Strings.Autoload.sumPhotos)
        XCTAssertEqual(made(.wifi, .init(off: true)).summary(size), Strings.Autoload.off)
        XCTAssertEqual(made(.wifi, .init(photos: false, videoMax: 0)).summary(size), Strings.Autoload.off)
        XCTAssertEqual(made(.wifi, .init(photos: false, videoMax: 0, fileMax: 5 * megabyte)).summary(size), Strings.Autoload.sumFiles("5"))
        XCTAssertEqual(made(.wifi, .init(fileMax: 5 * megabyte)).summary(size), Strings.Autoload.sumAll("20", "5"))
    }

    func testAChangeIsAtWorkAtOnce() throws {
        let suite = "media-form-" + UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let autoload = MediaAutoload(defaults: defaults)
        autoload.network = .mobile
        var form = autoload.form(.mobile)
        XCTAssertFalse(autoload.loads(.video, size: megabyte))
        form.videos = true
        autoload.save(form, for: .mobile)
        XCTAssertTrue(autoload.loads(.video, size: megabyte))
        XCTAssertEqual(MediaAutoload(defaults: defaults).form(.mobile), form, "kept on the device")
        autoload.served(Data(#"{"version":1,"mobile":{"photos":false}}"#.utf8))
        XCTAssertFalse(autoload.form(.mobile).photos, "what the person did not touch follows the server")
        XCTAssertTrue(autoload.form(.mobile).videos)
    }
}
