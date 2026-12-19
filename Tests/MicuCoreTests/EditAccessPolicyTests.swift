// SPDX-License-Identifier: MIT
import XCTest
@testable import MicuCore

final class EditAccessPolicyTests: XCTestCase {
    private let all = "synthetic-all-applications"

    func testScopedChecksAreSpecificSilentAndReflectPermissionChanges() {
        let policy = EditAccessPolicy(scoped: true, allApplicationsTarget: all)
        var calls: [(String?, Bool)] = []
        var permitted = false
        let check: (String?, Bool) -> Bool = { target, prompt in
            calls.append((target, prompt))
            return permitted
        }
        XCTAssertFalse(policy.allowed(.allApplications, check: check))
        permitted = true
        XCTAssertTrue(policy.allowed(.allApplications, check: check))
        XCTAssertTrue(policy.allowed(.application("org.example.future"), check: check))
        permitted = false
        XCTAssertFalse(policy.allowed(.application("org.example.future"), check: check))
        XCTAssertEqual(calls.map(\.0), [all, all, "org.example.future", "org.example.future"])
        XCTAssertTrue(calls.allSatisfy { !$0.1 })
    }

    func testRequestUsesOnlyExplicitScopeAndPrompts() {
        let policy = EditAccessPolicy(scoped: true, allApplicationsTarget: all)
        var calls: [(String?, Bool)] = []
        let check: (String?, Bool) -> Bool = { target, prompt in
            calls.append((target, prompt))
            return false
        }
        policy.request(.application("org.example.editor"), check: check)
        policy.request(.allApplications, check: check)
        XCTAssertEqual(calls.map(\.0), ["org.example.editor", all])
        XCTAssertTrue(calls.allSatisfy(\.1))
    }

    func testInvalidApplicationTargetsCannotCheckOrRequest() {
        let policy = EditAccessPolicy(scoped: true, allApplicationsTarget: all)
        var called = false
        let check: (String?, Bool) -> Bool = { _, _ in called = true; return true }
        for id in ["", all] {
            XCTAssertFalse(policy.allowed(.application(id), check: check))
            policy.request(.application(id), check: check)
        }
        XCTAssertFalse(called)
    }

    func testOlderSDKFailsClosedForAllAndForPrompts() {
        let policy = EditAccessPolicy(scoped: true, allApplicationsTarget: nil)
        var calls: [(String?, Bool)] = []
        let check: (String?, Bool) -> Bool = { target, prompt in
            calls.append((target, prompt))
            return true
        }
        XCTAssertFalse(policy.allowed(.allApplications, check: check))
        policy.request(.allApplications, check: check)
        policy.request(.application("org.example.editor"), check: check)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(policy.allowed(.application("org.example.editor"), check: check))
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, "org.example.editor")
        XCTAssertEqual(calls.first?.1, false)
    }

    func testOlderOSChecksGlobalTrustWithoutPrompting() {
        let policy = EditAccessPolicy(scoped: false, allApplicationsTarget: nil)
        var calls: [(String?, Bool)] = []
        let check: (String?, Bool) -> Bool = { target, prompt in
            calls.append((target, prompt))
            return true
        }
        XCTAssertTrue(policy.allowed(.allApplications, check: check))
        XCTAssertTrue(policy.allowed(.application("org.example.editor"), check: check))
        policy.request(.allApplications, check: check)
        policy.request(.application("org.example.editor"), check: check)
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls.allSatisfy { $0.0 == nil && !$0.1 })
        XCTAssertFalse(policy.allowed(.application(""), check: check))
        XCTAssertEqual(calls.count, 2)
    }
}
