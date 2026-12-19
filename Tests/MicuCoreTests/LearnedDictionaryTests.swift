import XCTest
@testable import MicuCore

final class LearnedDictionaryTests: XCTestCase {
    func testCaseCorrectionAndUnsafeEdits() {
        XCTAssertEqual(EditLearning.candidate(original: "Githubを使う", edited: "GitHubを使う"), DictionaryEntry(term: "GitHub", alias: "Github"))
        XCTAssertNil(EditLearning.candidate(original: "午後3時", edited: "午後4時"))
        XCTAssertNil(EditLearning.candidate(original: "参加します", edited: "参加しません"))
        XCTAssertNil(EditLearning.candidate(original: "文章", edited: "文章を追記"))
    }
    func testJapaneseExamples() {
        for (a, b, alias, term) in [
            ("今日はタイプレスを使う", "今日はTypelessを使う", "タイプレス", "Typeless"),
            ("チャットジーピーティーを使う", "ChatGPTを使う", "チャットジーピーティー", "ChatGPT"),
            ("よしださん", "吉田さん", "よしだ", "吉田"),
            ("斎藤さん", "齋藤さん", "斎藤", "齋藤")
        ] { XCTAssertEqual(EditLearning.candidate(original: a, edited: b), DictionaryEntry(term: term, alias: alias)) }
        XCTAssertNil(EditLearning.candidate(original: "パスワードはタイプレス", edited: "パスワードはTypeless"))
    }
    func testOnlyTheCorrectedWordIsEvaluated() {
        for (alias, term) in [("タイプレス", "Typeless"), ("コーデックス", "Codex"), ("ギットハブ", "GitHub"), ("オープンエーアイ", "OpenAI"), ("クロード", "Claude"), ("スイフトユーアイ", "SwiftUI")] {
            XCTAssertEqual(EditLearning.candidate(original: "2026年に\(alias)を使う。", edited: "2026年に\(term)を使う。"),
                           DictionaryEntry(term: term, alias: alias), alias)
        }
        for (a, b) in [("タイプレス", "Banana"), ("タイプレス", "Microsoft"), ("リンゴ", "Today"),
                       ("秘密はGithub", "秘密はGitHub"), ("password Github", "password GitHub"),
                       ("Github_12", "GitHub_12"), ("A/Github", "A/GitHub"), ("Github@abc.jp", "GitHub@abc.jp"),
                       ("五個", "十個"), ("タイプレスとタイプレス", "TypelessとTypeless"),
                       ("次はタイプレス", "次はTypelessです"), ("ひと", "一人")] {
            XCTAssertNil(EditLearning.candidate(original: a, edited: b), a)
        }
    }
    func testWordPairsArePrivateAndNoContextIsStored() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("auto.json")
        let store = LearnedDictionary(fileURL: file)
        let entry = try XCTUnwrap(EditLearning.candidate(original: "今日はタイプレスを使う", edited: "今日はTypelessを使う"))
        XCTAssertTrue(try store.add(entry, manual: []))
        let data = try Data(contentsOf: file)
        XCTAssertEqual(try JSONDecoder().decode([[String:String]].self, from: data), [["term": "Typeless", "alias": "タイプレス"]])
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        XCTAssertTrue(store.merged(with: [.init(term: "タイプレス")]).count == 1)
    }
    func testCorruptStorage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("auto.json")
        try Data("invalid".utf8).write(to: file)
        let store = LearnedDictionary(fileURL: file)
        XCTAssertThrowsError(try store.entries())
        XCTAssertThrowsError(try store.add(DictionaryEntry(term: "GitHub", alias: "Github"), manual: []))
        XCTAssertEqual(store.merged(with: []), [])
    }
    func testStorageAndManualPriority() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LearnedDictionary(fileURL: dir.appendingPathComponent("auto.json"))
        let entry = DictionaryEntry(term: "GitHub", alias: "Github")
        XCTAssertTrue(try store.add(entry, manual: []))
        XCTAssertFalse(try store.add(entry, manual: []))
        XCTAssertFalse(try store.add(DictionaryEntry(term: "Other", alias: "Github"), manual: []))
        XCTAssertFalse(try store.add(DictionaryEntry(term: "Final", alias: "GitHub"), manual: []))
        XCTAssertFalse(try store.add(DictionaryEntry(term: "Github", alias: "Other"), manual: []))
        XCTAssertFalse(try store.add(DictionaryEntry(term: "Final", alias: "Other"), manual: [DictionaryEntry(term: "Manual", alias: "Other")]))
        XCTAssertEqual(try LearnedDictionary(fileURL: dir.appendingPathComponent("auto.json")).entries(), [entry])
        XCTAssertEqual(try store.entries(), [entry])
        XCTAssertEqual(store.merged(with: [DictionaryEntry(term: "Other", alias: "Github")]).count, 1)
        try store.remove(entry)
        XCTAssertTrue(try store.entries().isEmpty)
    }
}
