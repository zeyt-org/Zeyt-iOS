import XCTest

/// The chat's «+» pressed again while its sheet is still closing.
final class PlusTests: QuickTapsCase {
    /// From the closing to the next «+», in milliseconds; a play takes about 260 itself, so the first ones come as fast as can be.
    private static let pauses = [0, 100, 200, 400, 700]

    func testCross() throws { try reopen { self.quick($0) } }
    func testSwipeDown() throws { try reopen { self.swipeDown(from: CGPoint(x: self.app.frame.midX, y: $0.y - 30)) } }

    private func reopen(_ close: (CGPoint) -> Void) throws {
        openChat()
        let plus = middle(button("Добавить вложение"))
        for pause in Self.pauses {
            if sheetCross == nil { button("Добавить вложение").tap() }
            rest(1.3)
            let cross = try XCTUnwrap(sheetCross, "лист не открылся и в покое")
            let start = Date()
            close(cross)
            rest(max(0, Double(pause) / 1000 - Date().timeIntervalSince(start)))
            quick(plus)
            rest(1.6)
            XCTAssertNotNil(sheetCross, "«+» через \(pause) мс после закрытия не открыл лист")
        }
        try closeSheet()
        chatAnswers()
    }

    func testFiveOnEnd() throws {
        openChat()
        let plus = middle(button("Добавить вложение"))
        button("Добавить вложение").tap(); rest(1.3)
        let cross = try XCTUnwrap(sheetCross)
        for _ in 0..<Self.times { quick(cross); quick(plus); rest(0.35) }
        rest(1.6)
        try closeSheet()
        chatAnswers()
    }

    private func closeSheet() throws {
        if let cross = sheetCross { quick(cross) }
        rest(1.5)
        XCTAssertNil(sheetCross, "лист не закрылся")
    }

    /// «Опрос» pressed twice opens one page: one «Назад» leaves it.
    func testPollRowTwice() throws {
        openChat("Weekend crew")
        for _ in 0..<Self.times {
            button("Добавить вложение").tap(); rest(1.2)
            twice(middle(button("Опрос"))); rest(1.5)
            XCTAssertTrue(app.buttons["Добавить вариант"].exists, "опрос не открылся")
            let back = app.buttons.matching(identifier: "chevron.backward").firstMatch
            quick(middle(back)); rest(1.3)
            XCTAssertFalse(app.buttons["Добавить вариант"].exists, "опрос открылся дважды")
            try closeSheet()
        }
        chatAnswers()
    }

    /// «Файл» pressed twice: the system's files come up once and go once.
    func testFileRowTwice() throws {
        openChat()
        for _ in 0..<Self.times {
            button("Добавить вложение").tap(); rest(1.2)
            twice(middle(button("Файл"))); rest(2)
            XCTAssertNil(sheetCross, "файлы не открылись")
            swipeDown(from: CGPoint(x: app.frame.midX, y: app.frame.height * 0.43)); rest(1.6)
            try closeSheet()
            XCTAssertTrue(button("Добавить вложение").isHittable, "над чатом что-то осталось")
        }
        chatAnswers()
    }
}

/// The chat itself and the ways in and out of it.
final class ChatTests: QuickTapsCase {
    func testSendTwice() {
        openChat()
        chatAnswers()
        for turn in 1...Self.times {
            let words = "quick \(turn)"
            app.typeText(words)
            twice(middle(button("Отправить"))); rest(1.5)
            let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Вы, \(words),")).count
            XCTAssertEqual(sent, 1, "«\(words)» отправлено раз: \(sent)")
        }
    }

    func testBackAndIn() {
        openDemo()
        let same = middle(row("Adam (Design)")), other = middle(row("Weekend crew"))
        let back = CGPoint(x: 38, y: 84)
        quick(same); rest(1.5)
        for turn in 1...Self.times {
            quick(back); quick(turn % 2 == 1 ? same : other); rest(1.8)
            XCTAssertTrue(button("Добавить вложение").isHittable, "раз \(turn): чат не открылся")
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", turn % 2 == 1 ? "Adam (Design)" : "Weekend crew")).firstMatch.exists, "раз \(turn): открыт не тот чат")
        }
        chatAnswers()
    }

    /// Two rows pressed one after the other: one chat, and one «Назад» leaves it.
    func testTwoRows() {
        openDemo()
        let first = middle(row("Adam (Design)")), second = middle(row("Weekend crew")), back = CGPoint(x: 38, y: 84)
        for turn in 1...Self.times {
            twice(first, second); rest(1.8)
            XCTAssertTrue(button("Добавить вложение").isHittable, "раз \(turn): чат не открылся")
            quick(back); rest(1.5)
            XCTAssertTrue(button("Новый чат").isHittable, "раз \(turn): один «Назад» не вернул к списку")
        }
    }

    /// «Заметки»: the search on the right of the header finds a note and gives the chat back.
    func testNotesSearch() {
        openDemo()
        row("Заметки").tap()
        XCTAssertTrue(button("Добавить вложение").waitForExistence(timeout: 10)); rest()
        chatAnswers()
        for words in ["купить хлеб", "сдать отчёт"] { app.typeText(words); quick(middle(button("Отправить"))); rest(1.5) }
        // The first message brings the demonstration's two banners over the header (DemoChatServer.mentionLater): the last one gone first.
        let banner = starts("Weekend crew, John зовёт")
        XCTAssertTrue(banner.waitForExistence(timeout: 20)); XCTAssertTrue(banner.waitForNonExistence(timeout: 20)); rest()
        keep("notes")
        for turn in 1...Self.times {
            quick(middle(button("Поиск"))); rest(1.5)
            app.typeText("хлеб"); rest(2)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == '1 из 1'")).firstMatch.exists, "раз \(turn): заметка не нашлась")
            if turn == 1 { keep("notes-search") }
            button("Закрыть поиск").tap(); rest(1.5)
            XCTAssertTrue(button("Добавить вложение").isHittable, "раз \(turn): поиск не закрылся")
        }
        chatAnswers()
    }

    func testProfile() {
        openChat()
        let name = CGPoint(x: app.frame.midX, y: 138), back = CGPoint(x: 38, y: 84)
        quick(name); rest(1.5)
        for turn in 1...Self.times {
            quick(back); quick(name); rest(1.8)
            XCTAssertTrue(button("Править").isHittable, "раз \(turn): профиль не открылся")
        }
        quick(back); rest(1.5)
        chatAnswers()
    }

    /// The photo comes back into its bubble every time.
    func testPhoto() {
        openChat()
        let photo = CGPoint(x: 150, y: 560), back = CGPoint(x: 38, y: 86)
        let place = CGRect(x: 40, y: 420, width: 200, height: 300)
        let before = shade(place)
        quick(photo); rest(1.5)
        for turn in 1...Self.times {
            quick(back); quick(photo); rest(1.8)
            XCTAssertTrue(button("Переслать или поделиться").isHittable, "раз \(turn): фото не открылось")
        }
        quick(back); rest(1.5)
        keep("чат")
        XCTAssertFalse(button("Переслать или поделиться").exists)
        XCTAssertEqual(shade(place), before, accuracy: 0.03, "фото пропало из ленты")
        chatAnswers()
    }
    /// The photo closed by its «Назад», the chat left by its own in the same place at once.
    func testBackAfterPhoto() {
        openChat()
        for turn in 1...2 {
            quick(CGPoint(x: 150, y: 560)); rest(1.5)
            XCTAssertTrue(button("Переслать или поделиться").isHittable, "раз \(turn): фото не открылось")
            quick(CGPoint(x: 38, y: 86)); quick(CGPoint(x: 38, y: 86)); rest(1.5)
            XCTAssertTrue(row("John").isHittable, "раз \(turn): «Назад» после фото потерялось")
            row("Adam (Design)").tap(); rest(1.5)
        }
    }
    /// A short flick down, too quick for its speed to be told as it begins.
    func testPhotoFlick() {
        openChat()
        for turn in 1...3 {
            quick(CGPoint(x: 150, y: 560)); rest(1.5)
            XCTAssertTrue(button("Переслать или поделиться").isHittable, "раз \(turn): фото не открылось")
            let touch = QuickTouch()
            touch.drag(from: CGPoint(x: 200, y: 400), to: CGPoint(x: 200, y: 520), at: 0, duration: 0.1)
            XCTAssertTrue(touch.play()); rest(1.3)
            XCTAssertFalse(button("Переслать или поделиться").exists, "раз \(turn): рывок не закрыл фото")
        }
    }
    /// One closed and another opened at once: the photo and the video of one chat by turns, each the one pressed.
    func testOtherPhoto() {
        openDemo()
        row("Архив").tap(); rest(1.5)
        row("Noah").tap(); rest(1.5)
        app.swipeUp(); app.swipeUp(); rest(1.5)
        let photo = CGPoint(x: 150, y: row("Фото, Last year").frame.maxY - 60), video = CGPoint(x: 150, y: middle(row("Видео, The encore")).y)
        let back = CGPoint(x: 38, y: 86), whole = CGRect(x: 40, y: 200, width: 220, height: 560)
        let before = shade(whole)
        quick(photo); rest(1.5)
        for turn in 1...Self.times {
            for (point, place) in [(video, "2 из 2"), (photo, "1 из 2")] {
                quick(back); quick(point); rest(1.8)
                XCTAssertTrue(app.staticTexts[place].exists, "раз \(turn): не открылось \(place)")
            }
        }
        keep("фото")
        quick(back); rest(1.5)
        XCTAssertFalse(button("Переслать или поделиться").exists)
        keep("чат")
        XCTAssertEqual(shade(whole), before, accuracy: 0.03, "фото или видео пропало из ленты")
        chatAnswers()
    }
    /// The mean brightness of a part of the screen, 0…1.
    private func shade(_ part: CGRect) -> Double {
        guard let whole = app.screenshot().image.cgImage else { return -1 }
        let scale = CGFloat(whole.width) / app.frame.width
        guard let cut = whole.cropping(to: part.applying(CGAffineTransform(scaleX: scale, y: scale))) else { return -1 }
        var pixels = [UInt8](repeating: 0, count: 32 * 32)
        let context = CGContext(data: &pixels, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        context?.draw(cut, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        return pixels.reduce(0) { $0 + Double($1) } / Double(pixels.count) / 255
    }

    func testMessageMenu() {
        openChat()
        let message = middle(app.textViews["Perfect. Look where we're going"].firstMatch), away = CGPoint(x: 370, y: 640)
        hold(message); rest(1)
        for turn in 1...Self.times {
            quick(away); hold(message); rest(1)
            XCTAssertTrue(button("Ответить").isHittable, "раз \(turn): меню не открылось")
        }
        quick(away); rest(1.2)
        XCTAssertFalse(button("Ответить").exists)
        chatAnswers()
    }

    /// «Ответить» pressed twice as its menu folds: one reply, and the field takes words.
    func testReplyTwice() {
        openChat()
        for turn in 1...Self.times {
            hold(middle(app.textViews["Perfect. Look where we're going"].firstMatch)); rest(1)
            twice(middle(button("Ответить"))); rest(1.5)
            XCTAssertFalse(button("Ответить").exists, "раз \(turn): меню осталось")
            XCTAssertTrue(app.keyboards.firstMatch.exists, "раз \(turn): поле ответа не открылось")
            // Away with the keyboard, so the message is back in its place.
            quick(CGPoint(x: 38, y: 84)); rest(1.5)
            row("Adam (Design)").tap(); rest(1.5)
        }
        chatAnswers()
    }

    /// The question a menu's row asks comes every time.
    func testDeleteQuestion() {
        openChat()
        let message = middle(app.textViews["Perfect. Look where we're going"].firstMatch)
        for turn in 1...Self.times {
            hold(message); rest(1)
            quick(middle(button("Удалить"))); rest(1.5)
            XCTAssertTrue(asks("Удалить сообщение?"), "раз \(turn): вопроса нет")
            quick(CGPoint(x: 370, y: 640)); rest(0.4)
        }
        rest(1.2)
        chatAnswers()
    }

    func testStickersAndKeyboard() {
        openChat()
        for turn in 1...Self.times {
            quick(middle(button("Стикеры"))); rest(0.15)
            quick(middle(button("Клавиатура"))); rest(1.2)
            XCTAssertTrue(app.keyboards.firstMatch.exists, "раз \(turn): клавиатуры нет")
        }
        // Six on end, by the place: back to the keyboard.
        let place = middle(button("Стикеры"))
        for _ in 0..<6 { quick(place) }
        rest(1.5)
        XCTAssertTrue(button("Стикеры").exists || button("Клавиатура").exists)
        app.typeText("a")
        XCTAssertTrue(button("Отправить").waitForExistence(timeout: 3))
    }
}

/// The list, the profile tab, stories and calls.
final class AroundTests: QuickTapsCase {
    func testSearch() {
        openDemo()
        let field = CGPoint(x: 200, y: 150), close = CGPoint(x: 364, y: 92)
        quick(field); rest(1.3)
        for turn in 1...Self.times {
            quick(close); quick(field); rest(1.5)
            XCTAssertTrue(app.keyboards.firstMatch.exists, "раз \(turn): поиск не открылся")
        }
        app.typeText("Weekend"); rest(1)
        XCTAssertTrue(row("Weekend crew").exists)
        quick(close); rest(1.3)
        XCTAssertTrue(button("Новый чат").isHittable)
    }

    func testRowMenuDelete() {
        openDemo()
        for turn in 1...Self.times {
            hold(middle(row("John"))); rest(1.2)
            quick(middle(button("Удалить"))); rest(1.5)
            XCTAssertTrue(asks("Удалить чат с John?"), "раз \(turn): вопроса нет")
            quick(CGPoint(x: 200, y: 740)); rest(0.4)
        }
    }

    func testBlockQuestion() {
        openChat()
        quick(CGPoint(x: app.frame.midX, y: 138)); rest(1.5)
        app.swipeUp(); app.swipeUp(); rest()
        let block = middle(button("Заблокировать"))
        for turn in 1...Self.times {
            quick(block); rest(1.3)
            XCTAssertTrue(asks("Заблокировать Adam (Design)?"), "раз \(turn): вопроса нет")
            quick(CGPoint(x: 370, y: 700)); rest(0.4)
        }
    }

    /// A story from its ring in the list: closed and opened again, then leafed through by quick taps.
    func testStories() {
        openDemo()
        let ring = CGPoint(x: 46, y: middle(row("Adam (Design)")).y)
        quick(ring); rest(1.8)
        XCTAssertFalse(button("Новый чат").isHittable, "история не открылась и в покое")
        for turn in 1...Self.times {
            swipeDown(from: CGPoint(x: 200, y: 300)); rest(0.3)
            quick(ring); rest(1.8)
            XCTAssertFalse(button("Новый чат").isHittable, "раз \(turn): история не открылась")
        }
        // Few enough that the stories do not run out under them: a press after the last one would be the list's.
        for _ in 0..<3 { quick(CGPoint(x: 360, y: 450)) }
        rest(0.5)
        if !button("Новый чат").isHittable { swipeDown(from: CGPoint(x: 200, y: 300)); rest(2) }
        XCTAssertTrue(button("Новый чат").isHittable, "истории не закрылись")
        quick(middle(row("Weekend crew"))); rest(1.8)
        XCTAssertTrue(button("Добавить вложение").isHittable, "список не отвечает")
    }

    /// A sheet of the profile swiped away and another row pressed. UIKit gives the app no touch while an ordinary sheet
    /// goes (about 0.5 s), so the press comes right after that.
    func testProfileSheets() {
        openDemo()
        button("Профиль").tap(); rest()
        let code = middle(button("QR-код профиля")), name = middle(button("Задать имя пользователя"))
        for turn in 1...Self.times {
            quick(code); rest(1.5)
            XCTAssertFalse(button("Настройки").isHittable, "раз \(turn): QR не открылся")
            swipeDown(from: CGPoint(x: 200, y: 90)); rest(0.5)
            quick(name); rest(1.6)
            XCTAssertFalse(button("Настройки").isHittable, "раз \(turn): второй лист не открылся")
            swipeDown(from: CGPoint(x: 200, y: 90)); rest(1.5)
            XCTAssertTrue(button("Настройки").isHittable, "раз \(turn): лист не закрылся")
        }
    }

    /// Rows of the settings, in and out at once.
    func testSettingsRows() {
        openDemo()
        button("Профиль").tap(); rest()
        button("Настройки").tap(); rest(1.5)
        let first = middle(starts("Приватность")), second = middle(starts("Оформление")), back = CGPoint(x: 38, y: 84)
        for turn in 1...Self.times {
            quick(turn % 2 == 0 ? first : second); rest(1.3)
            XCTAssertFalse(starts("Уведомления").isHittable, "раз \(turn): страница не открылась")
            quick(back); quick(turn % 2 == 0 ? second : first); rest(1.3)
            XCTAssertFalse(starts("Уведомления").isHittable, "раз \(turn): вторая страница не открылась")
            quick(back); rest(1.3)
            XCTAssertTrue(starts("Уведомления").isHittable, "раз \(turn): «Назад» не вернул")
        }
    }

    func testCall() {
        openChat()
        func call() { quick(CGPoint(x: 364, y: 84)); rest(0.8); quick(middle(button("Аудиозвонок"))); rest(2.5) }
        for turn in 1...Self.times {
            call()
            let end = button("Завершить")
            XCTAssertTrue(end.waitForExistence(timeout: 4), "раз \(turn): звонок не открылся")
            quick(middle(end))
            // The call's last line stays for 1.6 s by design (CallStore.linger), over the chat's button.
            rest(2.2)
        }
        call()
        let microphone = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'микрофон'")).firstMatch
        let place = middle(microphone), was = "\(microphone.label) \(microphone.value ?? "")"
        for _ in 0..<6 { quick(place) }
        rest(1.2)
        XCTAssertEqual("\(microphone.label) \(microphone.value ?? "")", was, "микрофон после 6 нажатий не там, где был")
        quick(middle(button("Завершить"))); rest(2)
        XCTAssertTrue(button("Добавить вложение").isHittable)
    }
}

/// The screen of a call that is over goes at a tap; the call's last line would keep it 1.6 s (CallStore.linger).
final class EndedCallTests: QuickTapsCase {
    private let phone = CGPoint(x: 364, y: 84)
    private var centre: CGPoint { CGPoint(x: app.frame.midX, y: app.frame.midY) }
    private func call() { quick(phone); rest(0.8); quick(middle(button("Аудиозвонок"))) }

    /// Hung up, tapped away and called again before the last line would have gone by itself.
    func testTapAndCallAgain() {
        openChat()
        call()
        for turn in 1...Self.times {
            rest(2.5)
            let end = middle(button("Завершить"))
            quick(centre); rest(0.6)
            XCTAssertTrue(button("Завершить").exists, "раз \(turn): нажатие закрыло идущий звонок")
            // A tap may have put the controls away: they come back at the next.
            if !button("Завершить").isHittable { quick(centre); rest(0.6) }
            let start = Date()
            quick(end); quick(centre); rest(0.3); quick(phone)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "проба опоздала: экран ушёл бы сам")
            rest(0.8); quick(middle(button("Аудиозвонок")))
        }
        rest(2.5)
        quick(middle(button("Завершить"))); quick(centre); rest(1)
        XCTAssertTrue(button("Добавить вложение").isHittable)
        chatAnswers()
    }

    /// Nobody took it: a tap beside the buttons closes nothing, and each of them does its own.
    func testBusyKeepsItsButtons() {
        openChat("Adam (Design)", ["-demoCallBusy"])
        call()
        for name in ["Перезвонить", "Закрыть", "Написать"] {
            XCTAssertTrue(button("Перезвонить").waitForExistence(timeout: 8), "экран «Линия занята» не предложил кнопки")
            rest(0.6)
            let place = middle(button("Перезвонить"))
            quick(centre); quick(CGPoint(x: centre.x, y: place.y - 90)); rest(2)
            XCTAssertTrue(button("Перезвонить").exists, "нажатие рядом с кнопками закрыло экран")
            // The chat under the screen has a «Закрыть» of its own: the one in this row is meant.
            let row = app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex.map(\.frame)
            guard let choice = row.first(where: { abs($0.midY - place.y) < 30 }) else { XCTFail("нет кнопки «\(name)»"); return }
            quick(CGPoint(x: choice.midX, y: choice.midY)); rest(1)
            if name == "Перезвонить" { continue }
            XCTAssertFalse(button("Перезвонить").exists, "«\(name)» не закрыла экран")
            XCTAssertTrue(button("Добавить вложение").isHittable, "после «\(name)» чата нет")
            if name == "Закрыть" { call() }
        }
        chatAnswers()
    }

    /// A group's video chat I leave goes by itself, with no last line: its bar in the chat answers at once.
    func testVideoChat() {
        openChat("Weekend crew")
        let bar = CGPoint(x: 340, y: middle(starts("Видеочат, ")).y)
        quick(bar)
        for turn in 1...Self.times {
            rest(1.5)
            XCTAssertTrue(button("Присоединиться").exists, "раз \(turn): видеочат не открылся")
            quick(middle(button("Присоединиться"))); rest(3)
            // In a chat that goes on the same tap opens the screen John shows; its cross leads back.
            quick(centre); rest(1); quick(CGPoint(x: 34, y: 86)); rest(1)
            XCTAssertTrue(button("Выйти").isHittable, "раз \(turn): нажатие закрыло идущий видеочат")
            quick(middle(button("Выйти"))); rest(1)
            let leave = middle(button("Покинуть видеочат"))
            let start = Date()
            quick(leave); rest(0.5); quick(bar)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "проба опоздала: экран ушёл бы сам")
        }
        rest(1.5)
        XCTAssertTrue(button("Присоединиться").exists, "видеочат не открылся снова")
    }
}
