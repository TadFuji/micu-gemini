// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

final class SharedDictionaryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("micu-shared-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func fixture(_ folder: String, _ name: String, data: Data) throws -> URL {
        let directory = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    @discardableResult
    private func manualFixture(_ folder: String, _ text: String) throws -> URL {
        try fixture(folder, "dictionary.txt", data: Data(text.utf8))
    }

    @discardableResult
    private func learnedFixture(_ folder: String, _ records: [[String: String]]) throws -> URL {
        try fixture(folder, "auto-added.json", data: JSONEncoder().encode(records))
    }

    func testDefaultLocationsAreInSharedDirectory() {
        XCTAssertEqual(Array(DictionaryStore.defaultFileURL.pathComponents.suffix(2)), ["micu-shared", "dictionary.txt"])
        XCTAssertEqual(Array(LearnedDictionary.defaultFileURL.pathComponents.suffix(2)), ["micu-shared", "auto-added.json"])
    }

    func testMigratesAllFourLegacyDirectoriesIntoAnEmptyTemplateWithoutChangingOriginals() throws {
        try manualFixture("micu-shared", "# 空の辞書\n\n")
        let folders = ["micu-gemini", "micu-2", "micu-local", "micu"]
        let manualTexts = [
            "GeminiFixture\nCommonFixture\nfixturealias => FirstChoice\nfirstalias => SameTarget\n",
            "AppleFixture\nCommonFixture\nfixturealias => SecondChoice\nsecondalias => SameTarget\n",
            "LocalFixture\nfirstalias => SameTarget\n",
            "OriginalFixture\n"
        ]
        let learnedRecords = [
            [["term": "AutoFirst", "alias": "autocommon"], ["term": "AutoShared", "alias": "learnone"],
             ["term": "AutomaticChoice", "alias": "fixturealias"]],
            [["term": "AutoSecond", "alias": "autocommon"], ["term": "AutoShared", "alias": "learntwo"]],
            [["term": "AutoThird", "alias": "learnthird"], ["term": "AutoShared", "alias": "learnone"]],
            [["term": "AutoFourth", "alias": "learnfourth"]]
        ]
        var originals: [URL: Data] = [:]
        for index in folders.indices {
            let manualURL = try manualFixture(folders[index], manualTexts[index])
            let learnedURL = try learnedFixture(folders[index], learnedRecords[index])
            originals[manualURL] = try Data(contentsOf: manualURL)
            originals[learnedURL] = try Data(contentsOf: learnedURL)
        }

        let expectedManual: [DictionaryEntry] = [
            .init(term: "GeminiFixture"), .init(term: "CommonFixture"),
            .init(term: "FirstChoice", alias: "fixturealias"), .init(term: "SameTarget", alias: "firstalias"),
            .init(term: "AppleFixture"), .init(term: "SameTarget", alias: "secondalias"),
            .init(term: "LocalFixture"), .init(term: "OriginalFixture")
        ]
        let expectedLearned: [DictionaryEntry] = [
            .init(term: "AutoFirst", alias: "autocommon"), .init(term: "AutoShared", alias: "learnone"),
            .init(term: "AutomaticChoice", alias: "fixturealias"), .init(term: "AutoShared", alias: "learntwo"),
            .init(term: "AutoThird", alias: "learnthird"), .init(term: "AutoFourth", alias: "learnfourth")
        ]
        let learned = LearnedDictionary(sharedRoot: root)
        let manual = DictionaryStore(sharedRoot: root)
        XCTAssertEqual(try learned.entries(), expectedLearned)
        XCTAssertEqual(try manual.loadEntries(), expectedManual)
        XCTAssertEqual(manual.fileURL, root.appendingPathComponent("micu-shared/dictionary.txt"))

        let merged = learned.merged(with: try manual.loadEntries())
        XCTAssertEqual(merged, expectedManual + expectedLearned.filter { $0.alias != "fixturealias" })
        XCTAssertEqual(try DictionaryStore(sharedRoot: root).loadEntries(), expectedManual)
        XCTAssertEqual(try LearnedDictionary(sharedRoot: root).entries(), expectedLearned)
        let sharedJSON = try Data(contentsOf: root.appendingPathComponent("micu-shared/auto-added.json"))
        let actualRecords = try JSONDecoder().decode([[String: String]].self, from: sharedJSON)
        XCTAssertEqual(actualRecords, expectedLearned.map { ["term": $0.term, "alias": $0.alias!] })
        for (url, before) in originals {
            XCTAssertEqual(try Data(contentsOf: url), before, url.lastPathComponent)
        }
    }

    func testExistingSharedEntriesWinOverLegacyConflicts() throws {
        try manualFixture("micu-shared", "sharedalias => CurrentManual\n")
        try manualFixture("micu-gemini", "sharedalias => ObsoleteManual\nGeminiFixture\n")
        try learnedFixture("micu-shared", [["term": "CurrentLearned", "alias": "learnalias"]])
        try learnedFixture("micu-gemini", [["term": "ObsoleteLearned", "alias": "learnalias"], ["term": "NewLearned", "alias": "newalias"]])
        XCTAssertEqual(try DictionaryStore(sharedRoot: root).loadEntries(), [
            .init(term: "CurrentManual", alias: "sharedalias"), .init(term: "GeminiFixture")
        ])
        XCTAssertEqual(try LearnedDictionary(sharedRoot: root).entries(), [
            .init(term: "CurrentLearned", alias: "learnalias"), .init(term: "NewLearned", alias: "newalias")
        ])
    }

    func testDeletingAllMigratedEntriesDoesNotResurrectThemOnRestart() throws {
        try manualFixture("micu-2", "OldFixture\n")
        try learnedFixture("micu-local", [["term": "OldLearned", "alias": "oldalias"]])
        let manual = DictionaryStore(sharedRoot: root)
        let learned = LearnedDictionary(sharedRoot: root)
        XCTAssertEqual(try manual.loadEntries(), [.init(term: "OldFixture")])
        let old = try XCTUnwrap(learned.entries().first)
        let snapshot = try manual.readSnapshot()
        _ = try manual.saveRawText("# 全削除\n", ifUnchanged: snapshot.fingerprint)
        try learned.remove(old)
        for _ in 1...2 {
            XCTAssertTrue(try DictionaryStore(sharedRoot: root).loadEntries().isEmpty)
            XCTAssertTrue(try LearnedDictionary(sharedRoot: root).entries().isEmpty)
        }
    }

    func testCorruptLegacyFilesDoNotPreventHealthyMigrationOrResurrectDeletedEntriesAfterRepair() throws {
        let brokenManual = try fixture("micu-gemini", "dictionary.txt", data: Data([0xC3, 0x28]))
        let brokenLearned = try fixture("micu-gemini", "auto-added.json", data: Data("{invalid".utf8))
        try manualFixture("micu-2", "HealthyFixture\n")
        try learnedFixture("micu-2", [["term": "HealthyLearned", "alias": "healthyalias"]])
        let manual = DictionaryStore(sharedRoot: root)
        let learned = LearnedDictionary(sharedRoot: root)
        XCTAssertEqual(try manual.loadEntries(), [.init(term: "HealthyFixture")])
        let healthy = DictionaryEntry(term: "HealthyLearned", alias: "healthyalias")
        XCTAssertEqual(try learned.entries(), [healthy])
        XCTAssertEqual(try Data(contentsOf: brokenManual), Data([0xC3, 0x28]))
        XCTAssertEqual(try Data(contentsOf: brokenLearned), Data("{invalid".utf8))

        let snapshot = try manual.readSnapshot()
        _ = try manual.saveRawText("", ifUnchanged: snapshot.fingerprint)
        try learned.remove(healthy)
        try manualFixture("micu-gemini", "RepairedFixture\n")
        try learnedFixture("micu-gemini", [["term": "RepairedLearned", "alias": "repairedalias"]])
        XCTAssertEqual(try DictionaryStore(sharedRoot: root).loadEntries(), [.init(term: "RepairedFixture")])
        XCTAssertEqual(try LearnedDictionary(sharedRoot: root).entries(), [.init(term: "RepairedLearned", alias: "repairedalias")])
    }

    func testOptimisticEditingRejectsStaleSnapshotAfterAnotherStoreAppends() throws {
        let first = DictionaryStore(sharedRoot: root)
        let second = DictionaryStore(sharedRoot: root)
        XCTAssertTrue(try first.appendTerm("InitialFixture"))
        XCTAssertEqual(try first.loadEntries(), [.init(term: "InitialFixture")])
        let editing = try first.readSnapshot()
        XCTAssertTrue(try second.appendTerm("SecondFixture"))
        XCTAssertThrowsError(try first.saveRawText("EditedFixture\n", ifUnchanged: editing.fingerprint))
        XCTAssertEqual(try first.loadEntries(), [.init(term: "InitialFixture"), .init(term: "SecondFixture")])

        let refreshed = try first.readSnapshot()
        let updated = try first.saveRawText("EditedFixture\nSecondFixture\n", ifUnchanged: refreshed.fingerprint)
        XCTAssertNotEqual(updated, refreshed.fingerprint)
        XCTAssertEqual(try first.readSnapshot().fingerprint, updated)
        XCTAssertEqual(try second.loadEntries(), [.init(term: "EditedFixture"), .init(term: "SecondFixture")])
    }

    func testExternalSameSizeEditInvalidatesCacheAndSnapshot() throws {
        let store = DictionaryStore(sharedRoot: root)
        let initial = try store.readSnapshot()
        _ = try store.saveRawText("FixtureA\n", ifUnchanged: initial.fingerprint)
        let fixedDate = Date(timeIntervalSince1970: 1_765_700_000)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: store.fileURL.path)
        XCTAssertEqual(try store.loadEntries(), [.init(term: "FixtureA")])
        let editing = try store.readSnapshot()

        try Data("FixtureB\n".utf8).write(to: store.fileURL)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: store.fileURL.path)
        XCTAssertThrowsError(try store.saveRawText("FixtureC\n", ifUnchanged: editing.fingerprint))
        XCTAssertEqual(try store.loadEntries(), [.init(term: "FixtureB")])
        XCTAssertEqual(try store.readSnapshot().text, "FixtureB\n")
    }

    func testConcurrentInputAdditionsFromDistinctStoresPersistWithoutLoss() throws {
        let sharedRoot = try XCTUnwrap(root)
        let reader = DictionaryStore(sharedRoot: sharedRoot)
        XCTAssertTrue(try reader.loadEntries().isEmpty)
        let words = (1...12).map { "Fixture\($0)" }
        DispatchQueue.concurrentPerform(iterations: words.count) { index in
            do {
                let added = try DictionaryStore(sharedRoot: sharedRoot).appendTerm(words[index])
                XCTAssertTrue(added)
            } catch {
                XCTFail("Concurrent add failed: \(error)")
            }
        }
        let actual = try reader.loadEntries().map(\.term)
        XCTAssertEqual(actual.count, words.count)
        XCTAssertEqual(Set(actual), Set(words))
        XCTAssertFalse(try DictionaryStore(sharedRoot: sharedRoot).appendTerm(words[0]))
    }

    func testLearnedUpdatesAcrossInstancesRespectManualRules() throws {
        let manual = DictionaryStore(sharedRoot: root)
        let first = LearnedDictionary(sharedRoot: root)
        let second = LearnedDictionary(sharedRoot: root)
        let firstRule = DictionaryEntry(term: "FirstLearned", alias: "firstalias")
        let secondRule = DictionaryEntry(term: "SecondLearned", alias: "secondalias")
        XCTAssertTrue(try first.add(firstRule, manual: []))
        XCTAssertEqual(try second.entries(), [firstRule])
        XCTAssertTrue(try second.add(secondRule, manual: []))
        XCTAssertFalse(try first.add(secondRule, manual: []))
        XCTAssertEqual(try first.entries(), [firstRule, secondRule])
        XCTAssertTrue(try manual.appendTerm("firstalias => ManualChoice"))
        let manualRules = try manual.loadEntries()
        XCTAssertEqual(second.merged(with: manualRules), manualRules + [secondRule])
        XCTAssertFalse(try second.add(.init(term: "RejectedChoice", alias: "firstalias"), manual: manualRules))
        try first.remove(secondRule)
        XCTAssertEqual(try second.entries(), [firstRule])
    }

    func testManualDictionarySupportsFiveThousandEntriesAndRejectsFurtherAppend() throws {
        let store = DictionaryStore(sharedRoot: root)
        let lines = (1...4_999).map { "Fixture\($0)" }
        let snapshot = try store.readSnapshot()
        _ = try store.saveRawText(lines.joined(separator: "\n") + "\n", ifUnchanged: snapshot.fingerprint)
        XCTAssertEqual(try store.loadEntries().count, 4_999)
        XCTAssertTrue(try store.appendTerm("Fixture5000"))
        XCTAssertFalse(try store.appendTerm("Fixture5001"))
        XCTAssertEqual(try DictionaryStore(sharedRoot: root).loadEntries().map(\.term), lines + ["Fixture5000"])
        XCTAssertEqual(DictionaryStore.parse(text: (lines + ["Fixture5000", "Fixture5001"]).joined(separator: "\n")).count, 5_000)
    }

    func testSharedStorageProtectsDictionaryContentsAfterWriting() throws {
        let manual = DictionaryStore(sharedRoot: root)
        let learned = LearnedDictionary(sharedRoot: root)
        XCTAssertTrue(try manual.appendTerm("PrivateFixture"))
        XCTAssertTrue(try learned.add(.init(term: "PrivateLearned", alias: "privatealias"), manual: []))
        let snapshot = try manual.readSnapshot()
        _ = try manual.saveRawText("AnotherFixture\n", ifUnchanged: snapshot.fingerprint)
        XCTAssertTrue(try learned.add(.init(term: "AnotherLearned", alias: "anotheralias"), manual: []))
        let directory = root.appendingPathComponent("micu-shared", isDirectory: true)
        for (url, expected) in [(directory, 0o700), (manual.fileURL, 0o600), (directory.appendingPathComponent("auto-added.json"), 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, expected, url.lastPathComponent)
        }
    }

    func testLegacyPlainTermsThatLookLikeCommentsOrRulesRoundTrip() throws {
        try manualFixture("micu", "=> #話題\n=> A => B\n旧名 => 本名\n")
        try manualFixture("micu-2", "旧名 => 新名\n")
        let store = DictionaryStore(sharedRoot: root)
        XCTAssertEqual(try store.loadEntries(), [.init(term: "新名", alias: "旧名"), .init(term: "#話題"), .init(term: "A => B")])
        XCTAssertTrue(try store.readRawText().contains("# 競合（micu） 旧名 => 本名"))
    }

    func testSharedDirectoryCannotAliasAnOriginal() throws {
        let old = try manualFixture("micu", "Original\n")
        let shared = root.appendingPathComponent("micu-shared")
        try FileManager.default.createSymbolicLink(at: shared, withDestinationURL: old.deletingLastPathComponent())
        XCTAssertThrowsError(try DictionaryStore(sharedRoot: root).appendTerm("Another"))
        XCTAssertThrowsError(try LearnedDictionary(sharedRoot: root).add(.init(term: "Test", alias: "Example"), manual: []))
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "Original\n")
    }

    func testSharedFilesCannotBeSymbolicLinks() throws {
        let old = try manualFixture("micu", "Original\n")
        let shared = root.appendingPathComponent("micu-shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        for name in ["dictionary.txt", "auto-added.json"] {
            try FileManager.default.createSymbolicLink(at: shared.appendingPathComponent(name), withDestinationURL: old)
        }
        XCTAssertThrowsError(try DictionaryStore(sharedRoot: root).loadEntries())
        XCTAssertThrowsError(try LearnedDictionary(sharedRoot: root).entries())
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "Original\n")
    }
}
