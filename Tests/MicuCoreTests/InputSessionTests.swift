// SPDX-License-Identifier: MIT
import Foundation
import MicuInputBridge
import XCTest

final class InputSessionTests: XCTestCase {
    private let id = UUID()
    private let range = NSRange(location: 6, length: 2)
    private var prepare: InputRequest { .prepare(pid: 32, bundle: "test.editor", id: id) }
    private var commit: InputRequest {
        .commit(pid: 32, bundle: "test.editor", id: id, text: "了解。\nHi!", expires: 12.6)
    }

    private func handle(_ session: inout InputSession, _ request: InputRequest,
                        pid: Int32? = 32, bundle: String? = "test.editor",
                        secure: Bool = false, time: TimeInterval = 12) -> InputReply {
        session.handle(request, pid: pid, bundle: bundle, selection: range, secure: secure, now: time)
    }

    func testRequiresPreparationAndDeliversOnlyOnce() throws {
        var session = InputSession()
        XCTAssertEqual(handle(&session, commit), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        let transmitted = try JSONDecoder().decode(InputRequest.self, from: JSONEncoder().encode(commit))
        XCTAssertEqual(transmitted, commit)
        XCTAssertEqual(handle(&session, transmitted), .submitted)
        XCTAssertEqual(handle(&session, commit), .focusChanged)
    }

    func testFailsClosedOnUnknownOrChangedClientAndChangedSelection() {
        var session = InputSession()
        XCTAssertEqual(handle(&session, prepare, pid: nil), .focusChanged)
        XCTAssertEqual(handle(&session, prepare, bundle: "other"), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        XCTAssertEqual(handle(&session, commit, pid: 99), .focusChanged)
        XCTAssertEqual(handle(&session, commit), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        XCTAssertEqual(handle(&session, commit, bundle: nil), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        XCTAssertEqual(session.handle(commit, pid: 32, bundle: "test.editor", selection: nil,
                                      secure: false, now: 12), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        session.invalidate()
        XCTAssertEqual(handle(&session, commit), .focusChanged)
    }

    func testRejectsStaleRequestsAndSecureInput() {
        var session = InputSession()
        XCTAssertEqual(handle(&session, prepare, secure: true), .secure)
        XCTAssertEqual(handle(&session, prepare), .ready)
        XCTAssertEqual(handle(&session, commit, secure: true), .secure)
        XCTAssertEqual(handle(&session, commit), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        XCTAssertEqual(handle(&session, commit, time: 12.9), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        XCTAssertEqual(handle(&session, commit, time: 2), .focusChanged)
        XCTAssertEqual(handle(&session, prepare), .ready)
        XCTAssertEqual(handle(&session, .commit(pid: 32, bundle: "test.editor", id: UUID(),
                                                text: "x", expires: 12.6)), .focusChanged)
    }
}
