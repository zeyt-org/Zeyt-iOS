import Foundation

/// A poll as the reader sees it: the votes per option only once they may see results.
public struct Poll: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Sendable {
        public var text: String
        public var voters: Int
        public var chosen: Bool
        public var correct: Bool
        public init(text: String, voters: Int = 0, chosen: Bool = false, correct: Bool = false) {
            self.text = text; self.voters = voters; self.chosen = chosen; self.correct = correct
        }
    }
    public var id: String
    public var question: String
    public var options: [Option]
    public var anonymous: Bool
    public var multiple: Bool
    public var quiz: Bool
    public var explanation: String?
    public var total_voters: Int
    public var closed: Bool
    public var closes_at: Double?
    public var voted: Bool
    public var results_visible: Bool
    public var can_close: Bool?
    public var recent_voters: [String]?
    public init(id: String, question: String, options: [Option], anonymous: Bool = true, multiple: Bool = false, quiz: Bool = false, explanation: String? = nil,
                total_voters: Int = 0, closed: Bool = false, closes_at: Double? = nil, voted: Bool = false, results_visible: Bool = false, can_close: Bool? = nil) {
        self.id = id; self.question = question; self.options = options; self.anonymous = anonymous; self.multiple = multiple; self.quiz = quiz
        self.explanation = explanation; self.total_voters = total_voters; self.closed = closed; self.closes_at = closes_at; self.voted = voted
        self.results_visible = results_visible; self.can_close = can_close
    }
    /// The share of each option in whole percent: largest remainders, summing to 100.
    public var percents: [Int] {
        let votes = options.map(\.voters), total = votes.reduce(0, +)
        guard total > 0 else { return votes.map { _ in 0 } }
        let exact = votes.map { Double($0) * 100 / Double(total) }
        var whole = exact.map { Int($0) }
        let left = 100 - whole.reduce(0, +)
        for index in exact.indices.sorted(by: { exact[$0] - Double(whole[$0]) > exact[$1] - Double(whole[$1]) }).prefix(left) where votes[index] > 0 {
            whole[index] += 1
        }
        return whole
    }
    /// «Анонимный опрос», «Викторина», «Опрос»…, as the bubble titles it.
    public var kindTitle: String {
        if closed { return quiz ? Strings.Poll.quizClosed : Strings.Poll.pollClosed }
        if quiz { return anonymous ? Strings.Poll.anonymousQuiz : Strings.Poll.quiz }
        return anonymous ? Strings.Poll.anonymousPoll : Strings.Poll.poll
    }
    /// «12 голосов», «Пока никто не голосовал».
    public var votersText: String {
        if total_voters == 0 { return quiz ? Strings.Poll.noAnswers : Strings.Poll.noVotes }
        return quiz ? Strings.Poll.answers(total_voters) : Strings.Poll.votes(total_voters)
    }
}

/// A new poll, as the creation screen fills it and the outbox keeps it until it is sent.
public struct PollDraft: Codable, Equatable, Sendable {
    public var question: String
    public var options: [String]
    public var public_voters: Bool
    public var multiple: Bool
    public var quiz: Bool
    public var correct_option: Int
    public var explanation: String?
    public var closes_at: Double?
    public init(question: String, options: [String], public_voters: Bool = false, multiple: Bool = false, quiz: Bool = false, correct_option: Int = 0,
                explanation: String? = nil, closes_at: Double? = nil) {
        self.question = question; self.options = options; self.public_voters = public_voters; self.multiple = multiple; self.quiz = quiz
        self.correct_option = correct_option; self.explanation = explanation; self.closes_at = closes_at
    }
    /// Why it cannot be sent yet, or nil. The server checks the same.
    public var problem: String? {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if question.isEmpty { return Strings.Poll.ask }
        if question.count > 255 { return Strings.Poll.questionTooLong }
        if options.count < 2 { return Strings.Poll.twoOptions }
        if options.count > 10 { return Strings.Poll.tenOptions }
        if options.contains(where: { $0.count > 100 }) { return Strings.Poll.optionTooLong }
        if Set(options.map { $0.lowercased() }).count != options.count { return Strings.Poll.duplicateOptions }
        if quiz && !(0..<options.count).contains(correct_option) { return Strings.Poll.markCorrect }
        if (explanation ?? "").count > 200 { return Strings.Poll.explanationTooLong }
        return nil
    }
    /// What `send` carries: empty options dropped, the right answer counted among those left.
    public var payload: [String: Any] {
        let raw = options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let kept = raw.enumerated().filter { !$0.element.isEmpty }
        var value: [String: Any] = ["question": question.trimmingCharacters(in: .whitespacesAndNewlines), "options": kept.map(\.element),
                                    "public_voters": public_voters, "multiple": multiple && !quiz, "quiz": quiz]
        if quiz {
            value["correct_option"] = kept.firstIndex { $0.offset == correct_option } ?? 0
            if let explanation = explanation?.trimmingCharacters(in: .whitespacesAndNewlines), !explanation.isEmpty { value["explanation"] = explanation }
        }
        if let closes_at { value["closes_at"] = Int64(closes_at) }
        return value
    }
}
