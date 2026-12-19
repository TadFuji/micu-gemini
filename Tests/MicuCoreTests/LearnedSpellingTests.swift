import XCTest
@testable import MicuCore

final class LearnedSpellingTests: XCTestCase {
    func testSafeReplacementsAndProtection() {
        let entries = [DictionaryEntry(term: "Typeless", alias: "タイプレス"), DictionaryEntry(term: "GitHub", alias: "Github"), DictionaryEntry(term: "吉田", alias: "よしだ"), DictionaryEntry(term: "齋藤", alias: "斎藤")]
        XCTAssertEqual(LearnedSpelling.apply("次はタイプレスを試します。Github、よしださん、斎藤さん", entries: entries, protected: []), "次はTypelessを試します。GitHub、吉田さん、齋藤さん")
        XCTAssertEqual(LearnedSpelling.apply("Typeless GithubExtra `Github`", entries: entries, protected: []), "Typeless GithubExtra `Github`")
        XCTAssertEqual(LearnedSpelling.apply("Github", entries: entries, protected: ["Github"]), "Github")
    }

    func testIndexedCandidatesKeepPriorityAndBoundaries() {
        let rules = [DictionaryEntry(term: "LONG", alias: "あいう"),
                     DictionaryEntry(term: "SHORT", alias: "あい"),
                     DictionaryEntry(term: "GitHub", alias: "Github"),
                     DictionaryEntry(term: "OTHER", alias: "あいうえ")]
        let text = "あいうを、あいを、Github GithubExtra `Github` https://x.test/Github"
        XCTAssertEqual(LearnedSpelling.apply(text, entries: rules, protected: []),
                       "LONGを、SHORTを、GitHub GithubExtra `Github` https://x.test/Github")
        XCTAssertEqual(LearnedSpelling.apply("あいうを、あいを", entries: rules, protected: ["あいう"]),
                       "あいうを、SHORTを")
    }

    func testNamesAndIdentifierBoundaries() {
        let rules = [DictionaryEntry(term: "齋藤", alias: "斎藤"), DictionaryEntry(term: "GitHub", alias: "Github")]
        XCTAssertEqual(LearnedSpelling.apply("斎藤様に確認。斎藤から連絡。斎藤まで送る。斎藤さんに伝える。", entries: rules, protected: []),
                       "齋藤様に確認。齋藤から連絡。齋藤まで送る。齋藤さんに伝える。")
        for text in ["斎藤からだ", "斎藤様子", "斎藤さんま", "Github.com", "Github-config", "x.Github", "x-Github"] {
            XCTAssertEqual(LearnedSpelling.apply(text, entries: rules, protected: []), text)
        }
        XCTAssertEqual(LearnedSpelling.apply("Visit Github. Github.com is Github.", entries: rules, protected: []),
                       "Visit GitHub. Github.com is GitHub.")
        XCTAssertEqual(LearnedSpelling.apply("Github、Github!", entries: rules, protected: []), "GitHub、GitHub!")
    }

    func testDoesNotChain() {
        let rules = [DictionaryEntry(term: "Beta", alias: "Alpha"), DictionaryEntry(term: "Gamma", alias: "Beta")]
        XCTAssertEqual(LearnedSpelling.apply("Alpha Beta", entries: rules, protected: []), "Beta Beta")
    }
}

extension LearnedSpellingTests {
    func testProtectedOverlapAndLiterals() {
        let rules = [DictionaryEntry(term: "GitHub", alias: "Github"), DictionaryEntry(term: "XYZ", alias: "bc")]
        let text = "abc Github https://example.com/Github user@Github.com /tmp/Github Github/file"
        XCTAssertEqual(LearnedSpelling.apply(text, entries: rules, protected: ["abc"]), "abc GitHub https://example.com/Github user@Github.com /tmp/Github Github/file")
    }
}
