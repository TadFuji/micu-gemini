// SPDX-License-Identifier: MIT

/// Keep the all-apps request separate from any identifier supplied by a running app.
package struct EditAccessPolicy {
    package enum Scope: Equatable {
        case allApplications
        case application(String)
    }

    package let scoped: Bool
    private let allApplicationsTarget: String?

    package init(scoped: Bool, allApplicationsTarget: String?) {
        self.scoped = scoped
        self.allApplicationsTarget = allApplicationsTarget
    }

    package var canRequest: Bool { scoped && allApplicationsTarget?.isEmpty == false }

    private func target(for scope: Scope) -> String? {
        switch scope {
        case .allApplications:
            return allApplicationsTarget
        case .application(let id):
            guard !id.isEmpty, id != allApplicationsTarget else { return nil }
            return id
        }
    }

    package func allowed(_ scope: Scope, check: (String?, Bool) -> Bool) -> Bool {
        if !scoped {
            if case .application = scope, target(for: scope) == nil { return false }
            return check(nil, false)
        }
        guard let target = target(for: scope), !target.isEmpty else { return false }
        return check(target, false)
    }

    package func request(_ scope: Scope, check: (String?, Bool) -> Bool) {
        guard canRequest, let target = target(for: scope) else { return }
        _ = check(target, true)
    }
}
