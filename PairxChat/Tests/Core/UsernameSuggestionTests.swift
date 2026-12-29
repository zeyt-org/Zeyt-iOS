import XCTest
@testable import PairxChatCore

final class UsernameSuggestionTests: XCTestCase {
    func testCyrillicNameComesFirstThenFirstWordThenAddress() {
        let names = UsernameSuggestion.candidates(name: "Алина Сергеевна", email: "alse83@example.org")
        XCTAssertEqual(Array(names.prefix(3)), ["alina_sergeevna", "alina", "alse83"])
    }
    func testLatinNameAndDottedAddress() {
        let names = UsernameSuggestion.candidates(name: "Mira Lind", email: "mira.lindholm@example.org")
        XCTAssertEqual(Array(names.prefix(3)), ["mira_lind", "mira", "mira_lindholm"])
    }
    func testShortOrEmojiNameFallsBackToTheAddress() {
        XCTAssertEqual(UsernameSuggestion.candidates(name: "K", email: "kpetrova@example.org").first, "kpetrova")
        XCTAssertEqual(UsernameSuggestion.candidates(name: "🦦", email: "otter-98@example.org").first, "otter_98")
    }
    func testNumberedVariantsFollowTheBases() {
        let names = UsernameSuggestion.candidates(name: "Zarina", email: "zarochka@example.org")
        XCTAssertEqual(Array(names.prefix(4)), ["zarina", "zarochka", "zarina1", "zarochka1"])
        XCTAssertLessThanOrEqual(names.count, UsernameSuggestion.attempts)
    }
    func testEveryCandidateHasTheServersForm() {
        let samples = [("Хасан", "khasan.m@example.org"), ("Борис Орлов", "borlov@example.org"), ("bOris77", "boris77@example.org"),
                       ("qwerty7", "ahome@example.org"), ("Ӏалха Щукина-Ёлкина", "1abc@x.ru"), ("Admin", "syrnik77@example.org"),
                       ("Очень Длинное Имя Пользователя Здесь", "a@b.c"), ("Zoë Çelik", "zoe@x.com")]
        for (name, email) in samples {
            for candidate in UsernameSuggestion.candidates(name: name, email: email) {
                XCTAssertNil(FriendsUsername.problem(candidate), "\(name): \(candidate)")
                XCTAssertLessThanOrEqual(candidate.count, UsernameSuggestion.limit)
            }
        }
    }
    func testReservedWordsAndTooShortAreSkipped() {
        // «admin…» is kept by the server; «ab» is too short; the address gives the name.
        XCTAssertEqual(UsernameSuggestion.candidates(name: "Admin", email: "syrnik77@example.org").first, "syrnik77")
        XCTAssertEqual(UsernameSuggestion.candidates(name: "Ab", email: "x@y.z"), [])
    }
    func testLongNameIsCutWithoutTrailingUnderscore() {
        let first = UsernameSuggestion.candidates(name: "Очень Длинное Имя Пользователя", email: "a@b.c").first ?? ""
        XCTAssertEqual(first, "ochen_dlinnoe_imya_p")
        XCTAssertEqual(UsernameSuggestion.shape("abcdefghijklmnopqrs_tuv"), "abcdefghijklmnopqrs")
    }
    func testDiacriticsAndKazakhLetters() {
        XCTAssertEqual(UsernameSuggestion.latin("Zoë Çelik"), "zoe celik")
        XCTAssertEqual(UsernameSuggestion.latin("Әлихан Құдайберген"), "alikhan kudaybergen")
    }
    func testFirstFreeSkipsTakenAndUnreachable() async {
        var asked: [String] = []
        let free = await UsernameSuggestion.firstFree(["a1", "a2", "a3", "a4"]) { name in
            asked.append(name)
            switch name { case "a1": return false; case "a2": return nil; default: return true }
        }
        XCTAssertEqual(free, "a3")
        XCTAssertEqual(asked, ["a1", "a2", "a3"])
        let none = await UsernameSuggestion.firstFree(["b1"]) { _ in false }
        XCTAssertNil(none)
    }
    func testPromptMode() {
        XCTAssertNil(UsernamePrompt.mode(username: "zarina", required: true, dismissed: false))
        XCTAssertEqual(UsernamePrompt.mode(username: nil, required: true, dismissed: true), .required)
        XCTAssertEqual(UsernamePrompt.mode(username: "", required: false, dismissed: false), .optional)
        XCTAssertNil(UsernamePrompt.mode(username: nil, required: false, dismissed: true))
    }
    func testPromptMemory() {
        let defaults = UserDefaults(suiteName: "UsernamePromptTests")!
        defaults.removePersistentDomain(forName: "UsernamePromptTests")
        UsernamePrompt.require("acc", defaults: defaults)
        XCTAssertTrue(UsernamePrompt.isRequired("acc", defaults: defaults))
        XCTAssertFalse(UsernamePrompt.isRequired("other", defaults: defaults))
        UsernamePrompt.chosen("acc", defaults: defaults)
        XCTAssertFalse(UsernamePrompt.isRequired("acc", defaults: defaults))
        XCTAssertTrue(UsernamePrompt.wasDismissed("acc", defaults: defaults))
    }
}
