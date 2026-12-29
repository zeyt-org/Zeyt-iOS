import XCTest

/// What the quick-tap tests share. On the demonstration only: no account, no server.
class QuickTapsCase: XCTestCase {
    static let times = 5
    /// «light» or «dark» for the whole run: TEST_RUNNER_PAIRX_THEME=light xcodebuild test …; the app's own choice without it.
    static let theme = ProcessInfo.processInfo.environment["PAIRX_THEME"]
    let app = XCUIApplication()

    override func setUp() { continueAfterFailure = false }

    override func record(_ issue: XCTIssue) {
        // The screen it stopped on, in words and as a picture.
        let words = XCTAttachment(string: app.debugDescription), picture = XCTAttachment(screenshot: app.screenshot())
        words.lifetime = .keepAlways; picture.lifetime = .keepAlways
        var issue = issue
        issue.add(words); issue.add(picture)
        super.record(issue)
    }

    /// A picture of the screen in the results, to look at by eye.
    func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name; picture.lifetime = .keepAlways
        add(picture)
    }

    // MARK: Fingers that do not wait

    func quick(_ point: CGPoint) { let touch = QuickTouch(); touch.tap(point, at: 0); XCTAssertTrue(touch.play()) }
    /// Two touches about 50 ms apart.
    func twice(_ first: CGPoint, _ second: CGPoint? = nil) {
        let touch = QuickTouch(); touch.tap(first, at: 0); touch.tap(second ?? first, at: 0.1); XCTAssertTrue(touch.play())
    }
    func hold(_ point: CGPoint) { let touch = QuickTouch(); touch.hold(point, at: 0, duration: 0.6); XCTAssertTrue(touch.play()) }
    func swipeDown(from: CGPoint) {
        let touch = QuickTouch()
        touch.drag(from: from, to: CGPoint(x: from.x, y: app.frame.maxY - 50), at: 0, duration: 0.18)
        XCTAssertTrue(touch.play())
    }
    func rest(_ seconds: TimeInterval = 1) { Thread.sleep(forTimeInterval: seconds) }

    // MARK: Where things are

    func button(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }
    /// A row that says its value too: «Оформление, Тёмная».
    func starts(_ label: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch }
    func row(_ name: String) -> XCUIElement { app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }
    func middle(_ element: XCUIElement, _ name: String = #function, file: StaticString = #filePath, line: UInt = #line) -> CGPoint {
        XCTAssertTrue(element.waitForExistence(timeout: 5), "нет на экране: \(element)", file: file, line: line)
        return CGPoint(x: element.frame.midX, y: element.frame.midY)
    }
    /// A question is on the screen (a popover without «Отмена» since iOS 26).
    func asks(_ title: String) -> Bool { app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch.exists }
    /// The «+» sheet's cross, at its top left; the chat keeps other «Закрыть» elsewhere, out of sight.
    var sheetCross: CGPoint? {
        for cross in app.buttons.matching(NSPredicate(format: "label == 'Закрыть'")).allElementsBoundByIndex where cross.exists {
            let frame = cross.frame
            if frame.minX < 40, frame.minY > 40, frame.minY < 600 { return CGPoint(x: frame.midX, y: frame.midY) }
        }
        return nil
    }

    // MARK: Ways in

    func openDemo(_ arguments: [String] = []) {
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"] + arguments
        if let theme = Self.theme { app.launchArguments += ["-pairx.theme.v1", theme] }
        app.launch()
        let demo = button("Посмотреть интерфейс")
        XCTAssertTrue(demo.waitForExistence(timeout: 30))
        demo.tap()
        XCTAssertTrue(row("Adam (Design)").waitForExistence(timeout: 15))
        // The demonstration greets with the username step (and may with others) over the chats: closed first.
        for _ in 0..<5 {
            guard button("Закрыть").waitForExistence(timeout: 2) else { break }
            button("Закрыть").tap()
            _ = button("Закрыть").waitForNonExistence(timeout: 3)
        }
    }
    func openChat(_ name: String = "Adam (Design)", _ arguments: [String] = []) {
        openDemo(arguments)
        row(name).tap()
        XCTAssertTrue(button("Добавить вложение").waitForExistence(timeout: 10))
        rest()
    }
    /// The chat takes words: nothing invisible lies over it.
    func chatAnswers(file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textViews["Сообщение"].firstMatch
        (field.exists ? field : app.textViews.allElementsBoundByIndex.last ?? field).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "чат не отвечает", file: file, line: line)
    }
}
